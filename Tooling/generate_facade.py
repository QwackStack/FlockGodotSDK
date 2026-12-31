#!/usr/bin/env python3
"""Emits the C# facade from the GDScript surface.

    python Tooling/generate_facade.py --report   # what it can and cannot resolve
    python Tooling/generate_facade.py --write    # regenerate the bindings
    python Tooling/generate_facade.py --check    # CI: fail if the committed output has drifted

MAINTAINER TOOL. It is not part of the shipped addon and a customer never runs it: the facade is a
function of this SDK's own source, not of anything they own. What ships is its OUTPUT, committed under
addons/flock/bindings/csharp/Generated/ — so that output has to stay readable, reviewable C#, because it
is what a customer reads when they are debugging. `--check` is what stops it drifting from the source it
claims to mirror.

Contrast with Tooling/generate_endpoints.py, which is the same kind of tool for endpoints.gd, and with
the T2 content codegen, which is the opposite case: that one MUST run on the customer's machine because
it reads their dashboard content.

HOW A COMPLETION TYPE IS RESOLVED. Every provider method returns a FlockRequest, so the signature never
says what the handle completes with. In order:

  1. the doc comment says so — "Completes with a [FlockPlayerData]", the house style already in use;
  2. the body names it — a FlockThing.from_dict(...) in the builder callable;
  3. the method delegates to another one, which is then followed;
  4. otherwise it is reported, and emitted as a plain FlockResult carrying no value.

Only (1) is authoritative. The rest are conveniences that keep the annotation burden small, and
--report is how you see what is resting on a guess.
"""

import argparse
import difflib
import functools
import io
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ADDON = os.path.join(ROOT, "addons", "flock")
OUT_DIR = os.path.join(ADDON, "bindings", "csharp", "Generated")

ENUM = re.compile(r"^enum (\w+) \{\n(.*?)^\}", re.M | re.S)
# One value of an enum: the `##` lines above it, then its name.
ENUM_VALUE = re.compile(r"((?:[ \t]*##.*\n)*)[ \t]*([A-Z][A-Z0-9_]*),?\n")
FUNC = re.compile(r"^func ([a-z_][a-z0-9_]*)\((.*?)\)\s*->\s*([\w\[\]]+):", re.M | re.S)
CLASS_NAME = re.compile(r"^class_name (\w+)", re.M)
VAR = re.compile(r"^var ([a-z_][a-z0-9_]*)\s*:\s*(\w+(?:\[[^\]\n]*\])?)", re.M)
# Any public var, read or not: one VAR cannot read (`var x := 1`, no declared type) is ledgered.
VAR_LINE = re.compile(r"^var ([a-z][a-z0-9_]*)\b.*$", re.M)
CONST = re.compile(r"^const (\w+)\s*:?=\s*(.+)$", re.M)

DOC_COMPLETES = re.compile(
    r"[Cc]ompletes with (?:(?:an?|this)\s+)?(?:\[code\])?\[?(Dictionary\[String, int\]|[A-Za-z]\w*)\]?(?:\s+of\s+\[?([A-Za-z]\w*)\]?)?")
BODY_MODEL = re.compile(r"\b(Flock[A-Z]\w+)\.(from_dict|from_wire|list_from|make|queued)\s*\(")
DELEGATES = re.compile(r"^\treturn ([a-z_][a-z0-9_]*)\(", re.M)

# `Array[FlockShopItem]` and friends — a typed array of models.
TYPED_ARRAY = re.compile(r"^Array\[(Flock\w+)\]$")

# A number the server may leave out. GDScript has no nullable int, so such a member is declared
# `var count: Variant = null` and its doc opens by saying what it holds: "An [int], or null when the
# server did not say". That opening line is what makes it a `long?` in C# rather than a bare Variant.
NULLABLE_NUMBER = re.compile(r"^An? \[(int|float)\],? or null\b")
NULLABLE = {"int": ("long?", "NullableLong"), "float": ("double?", "NullableDouble")}

# Signals whose payload C# can only see as a Variant: an untyped or Variant parameter. --strict refuses
# them, because a handler would have to guess what it was handed.
VARIANT_SIGNALS = []

# Every public member this run could NOT express in C#, as (file, member, gdscript type).
#
# **The point is that it is a LEDGER rather than a bare `continue`.** Each skip used to be silent,
# which is how `FlockCommandResult.refusals` — the one member neither reference SDK models — reached
# C# as nothing at all while every gate stayed green. A type the generator does not know now fails
# --strict instead of vanishing.
DROPPED = []

# Models nothing C# can obtain ever hands out — see reachable_models. Populated per build.
UNREACHABLE = []

# Public `Array` members a model fills from a model list builder, as (file, member, element model).
# Such a member generates as an untyped Godot.Collections.Array, so C# can count the entries and read
# none of them. REACHABILITY CANNOT SEE THIS whenever the element model is handed out somewhere else,
# which is how FlockShop.shop_items shipped untyped while FlockShopItem was perfectly reachable.
UNTYPED_MODEL_LISTS = []
LIST_FILL = r"\.{member}\s*=\s*(Flock\w+)\.list_from(?:_wire)?\("

# Reachability, recorded while emitting. ROOTS are the model types C# can obtain directly: what a
# provider's handle completes with, and what an event carries. EDGES are the models a model hands on
# through a member or a method's return. A model reached by neither is a public C# type nobody can
# ever obtain an instance of.
ROOTS = set()
EDGES = {}


# GDScript type -> (C# type, how to read it out of a Variant).
SCALARS = {
    "String": ("string", "AsString()"),
    # 64-bit, because that is what a GDScript int and float hold: a C# int cut a file size past 2 GB,
    # and a C# float rounded every value past seven digits.
    "int": ("long", "AsInt64()"),
    "float": ("double", "AsDouble()"),
    "bool": ("bool", "AsBool()"),
    "Dictionary": ("Godot.Collections.Dictionary", "AsGodotDictionary()"),
    "Dictionary[String, String]": ("Godot.Collections.Dictionary<string, string>", "AsGodotDictionary<string, string>()"),
    "Dictionary[String, int]": ("Godot.Collections.Dictionary<string, long>", "AsGodotDictionary<string, long>()"),
    "Array": ("Godot.Collections.Array", "AsGodotArray()"),
    "Variant": ("Variant", ""),
    # Engine types, added by C1. A completion type is only accepted from a doc
    # comment when it is a Flock model or appears here, so an asset's bytes and
    # its decoded forms would otherwise fall through to an untyped result — the
    # surface would compile and quietly hand C# no value.
    #
    # `byte[]` rather than a PackedByteArray wrapper because that is what
    # Godot's own C# binding gives back, so it is the type a caller already
    # expects from Variant.AsByteArray().
    "PackedByteArray": ("byte[]", "AsByteArray()"),
    # Added by N2 for a scheduled notification's channels: a list of names that must
    # reach C# as names. `string[]` for the same reason as `byte[]` above — it is what
    # Variant.AsStringArray() already hands back.
    "PackedStringArray": ("string[]", "AsStringArray()"),
    "ImageTexture": ("ImageTexture", "As<ImageTexture>()"),
    "AudioStream": ("AudioStream", "As<AudioStream>()"),
    # Added by the connecting-players-directly ticket (G34) for starting the game's own networking: the API it starts on, and the peer it
    # completes with. C# names Godot's MultiplayerAPI MultiplayerApi.
    "MultiplayerAPI": ("MultiplayerApi", "As<MultiplayerApi>()"),
    "ENetMultiplayerPeer": ("ENetMultiplayerPeer", "As<ENetMultiplayerPeer>()"),
}

# Models whose C# counterpart is hand-written, so this must not emit one over the top.
#
# The generator wraps a model around a GodotObject handle, which is right for every model that ARRIVES
# IN A RESPONSE — the handle is the thing the server sent. A class that is only a namespace for static
# helpers never has an instance, so its wrapper would be a type nobody can obtain (--strict refuses it
# as unreachable), even though its statics alone would be emitted as C# statics on the script.
#
# Hand-written is also the better C# here: a static class with static methods, no interop at all.
HAND_WRITTEN_MODELS = {"leaderboard_window.gd", "multiplayer_session_settings.gd", "match_rules.gd",
                       "store_settings.gd"}

# Models the GAME builds and passes in, rather than ones a response hands out. A wrapper around a
# handle cannot be constructed from C#, so each is a hand-written plain C# class whose static
# ToVariant builds the GDScript object (a null stays null); a parameter of the type is passed
# through it. Each one's file is in HAND_WRITTEN_MODELS too.
INPUT_MODELS = {"FlockMultiplayerSessionSettings", "FlockMatchRules", "FlockStoreSettings"}

# A GDScript parameter typed Variant because GDScript has no Dictionary that can be null, keyed by
# (function, parameter): C# takes the type it holds, null meaning "keep", and sends a null as nil.
VARIANT_PARAMS = {("update", "data"): "Godot.Collections.Dictionary"}

# Members written by hand in a partial class beside the generated one, as (class, member): the
# generator leaves them out. FlockMultiplayerSession.approve_joining_player is typed and awaitable in
# C# (FlockMultiplayerSessionApproval.cs), where a Callable could only answer at once.
# FlockWallet.can_afford (FlockWallet.cs) and FlockStoreProvider.get_price_text (FlockStoreSettings.cs)
# take a FlockShopItem there, where they would take a Variant.
HAND_WRITTEN_MEMBERS = {("FlockMultiplayerSession", "approve_joining_player"), ("FlockWallet", "can_afford"),
                        ("FlockStoreProvider", "get_price_text")}

# C# types that are values: a null default makes no `?` for them.
VALUE_TYPES = {"long", "double", "bool", "Variant"}

# Providers, in the order the client declares them. The member name is the C# property name's source.
PROVIDERS = [
    ("auth", "FlockAuthProvider", "auth.gd", "Signing a player in and out, and their credentials."),
    ("game", "FlockGameProvider", "game.gd", "The game this API key belongs to, and its versions."),
    ("game_config", "FlockGameConfigProvider", "config.gd", "Remote config, patches and per-player features."),
    ("player", "FlockPlayerProvider", "player.gd",
     "Player data, writing it, the offline write queue behind it, and bans."),
    ("shop", "FlockShopProvider", "shop.gd", "Shops, what they sell, buying it and what a player owns."),
    ("store", "FlockStoreProvider", "store.gd", "Taking real money, so the shop sells real-money items too."),
    ("leaderboard", "FlockLeaderboardProvider", "leaderboard.gd", "Boards, standings and where the player stands."),
    ("assets", "FlockAssetProvider", "assets.gd", "The game's asset library, its bytes, and the cache behind them."),
    ("analytics", "FlockAnalyticsProvider", "analytics.gd", "Sessions, events, transactions and crash reports."),
    ("notifications", "FlockNotificationProvider", "notifications.gd", "The signed-in player's notification inbox."),
    ("multiplayer_service", "FlockMultiplayerProvider", "multiplayer_service.gd", "Parties, sessions and matchmaking."),
]

# Provider files deliberately absent from PROVIDERS, and the check in `_unlisted_providers` exists so
# it stays deliberate: a provider added to the addon without a row above generates NOTHING while every
# gate stays green, because --strict can only measure what this list points it at.
#
# commands.gd is internal: the player provider owns one, and its calls reach C# as the player's.
UNLISTED_PROVIDERS: set = {"commands.gd"}

def _unlisted_providers() -> list:
    """Provider files present in the addon but absent from PROVIDERS.

    A missing row is invisible to every other check: the file is never read, so
    nothing can be dropped, unresolved or unreachable, and --strict reports
    success over a surface that has silently lost a whole provider.
    """
    listed = {filename for _, _, filename, _ in PROVIDERS}
    present = {
        name
        for name in os.listdir(os.path.join(ADDON, "providers"))
        if name.endswith(".gd")
    }
    return sorted(present - listed - UNLISTED_PROVIDERS)


HEADER = """// <auto-generated>
//     Generated by Tooling/generate_facade.py from the GDScript surface.
//     Do not edit by hand — regenerate instead, or the next run will overwrite you:
//         python Tooling/generate_facade.py --write
// </auto-generated>
#nullable enable annotations

using Godot;
using System;
using System.Threading;
using System.Threading.Tasks;

namespace Flock
{
"""


# ── reading the GDScript ─────────────────────────────────────────────────────

def read(path):
    with io.open(path, encoding="utf-8") as f:
        return f.read()


def doc_above(src, idx):
    """The `##` block immediately above a definition, in source order."""
    lines = src[:idx].rstrip("\n").split("\n")
    out = []
    for line in reversed(lines):
        if line.startswith("##"):
            out.append(line[2:].strip())
        else:
            break
    return "\n".join(reversed(out))


def class_doc(src, name_match):
    """A class's `##` block: above `class_name`, or, as Godot writes it, the first block under `extends`."""
    above = doc_above(src, name_match.start())
    if above:
        return above
    lines = src[name_match.end():].split("\n")[1:]
    while lines and (lines[0].startswith("extends") or not lines[0].strip()):
        lines.pop(0)
    block = []
    while lines and lines[0].startswith("##"):
        block.append(lines.pop(0)[2:].strip())
    # A block running straight into a definition documents that definition, not the class.
    return "\n".join(block) if block and (not lines or not lines[0].strip()) else ""


def bodies(src, pattern=FUNC):
    """Yields (match, body) for every function, body running to the next definition."""
    hits = list(pattern.finditer(src))
    for i, m in enumerate(hits):
        end = hits[i + 1].start() if i + 1 < len(hits) else len(src)
        yield m, src[m.end():end]


def constants(src):
    out = {}
    for m in CONST.finditer(src):
        out[m.group(1)] = m.group(2).strip()
    return out


def pascal(name):
    return "".join(p.capitalize() if p else "" for p in name.split("_"))


def camel(name):
    p = pascal(name)
    return p[0].lower() + p[1:] if p else p


# ── resolving what a call completes with ─────────────────────────────────────

class Completion:
    """What a handle answers, and how confident we are about it."""

    def __init__(self, kind, source, element=None):
        self.kind = kind          # "" (no value), a scalar name, or a Flock model
        self.source = source      # doc | body | delegate | default
        self.element = element    # for arrays: the element type

    @property
    def is_array(self):
        return self.kind == "Array" and self.element is not None


def resolve(name, doc, body, index, seen=None):
    seen = seen or set()
    if name in seen:
        return Completion("", "default")
    seen.add(name)

    # EVERY match, not just the first. A doc may legitimately say "Completes with null when the
    # player has no row yet" before it names the type, and taking the first match made that phrase
    # win — dropping the model from the signature while still reporting the method as resolved.
    for m in DOC_COMPLETES.finditer(doc):
        first, second = m.group(1), m.group(2)
        if first == "Array" and second:
            return Completion("Array", "doc", second)
        if first in SCALARS or first.startswith("Flock"):
            return Completion(first, "doc")
        # Only the literal word "nothing" means "carries no value". NOT "null", which describes a
        # nullable value rather than the absence of one.
        if first.lower() == "nothing":
            return Completion("", "doc")

    found = BODY_MODEL.findall(body)
    if found:
        # The outermost build is the one the caller sees; the last mentioned wins for the
        # nested-builder shape these providers use. `list_from` builds a list of the model, not one.
        model, builder = found[-1]
        if builder == "list_from":
            return Completion("Array", "body", model)
        return Completion(model, "body")

    for target in DELEGATES.findall(body):
        if target in index:
            other_doc, other_body = index[target]
            deeper = resolve(target, other_doc, other_body, index, seen)
            if deeper.kind:
                return Completion(deeper.kind, "delegate", deeper.element)

    return Completion("", "default")


# ── emitting ─────────────────────────────────────────────────────────────────

# Models that declare signals are long-lived objects the SDK keeps up to date (a party, a session, a
# search): C# gets one wrapper per object, live properties and events. Filled by build() before emitting.
LONG_LIVED = set()


def wrap(cls):
    """How C# turns the GodotObject `o` into its wrapper: the one wrapper of a long-lived object."""
    return f"{cls}.For(o)" if cls in LONG_LIVED else f"new {cls}(o)"


def maybe_null(typed, doc):
    """A model a call's doc says may complete as null, marked so for a game that turns nullable warnings on."""
    if typed and typed.startswith("Flock") and not typed.endswith("[]") \
            and re.search(r"\bor null\b|\bnull when\b", doc):
        return typed + "?"
    return typed


def cs_type(completion):
    if not completion.kind:
        return None
    if completion.is_array:
        return f"{completion.element}[]"
    if completion.kind in SCALARS:
        return SCALARS[completion.kind][0]
    return completion.kind


def converter(completion):
    """The lambda that turns the result's Variant value into the C# type."""
    if completion.is_array:
        return f"v => FlockConvert.Array(v, o => {wrap(completion.element)})"
    if completion.kind in SCALARS:
        reader = SCALARS[completion.kind][1]
        return "v => v" if not reader else f"v => v.{reader}"
    return f"v => FlockConvert.Model(v, o => {wrap(completion.kind)})"


# GDScript container defaults are not expressible as C# default parameter values — a default has to
# be a compile-time constant, and `[]`/`{}` are not. Each becomes a null default plus a call-site
# fallback, so the caller may omit the argument and GDScript still receives the empty container its
# typed parameter requires.
CONTAINER_DEFAULTS = {
    "[]": ("null", "new Godot.Collections.Array()"),
    "{}": ("null", "new Godot.Collections.Dictionary()"),
    "PackedStringArray()": ("null", "System.Array.Empty<string>()"),
}


def literal(cs_type_name, value):
    """A GDScript default value written the way C# needs it for that parameter type."""
    if cs_type_name == "Variant":
        # Variant is a struct, so `null` is not a value it can take.
        return "default"
    return value


## Defaults that stayed a dotted symbol after every lookup. See params_of.
UNRESOLVED_DEFAULTS = []

_GLOBAL_CONSTS = None


@functools.cache
def csharp_constants():
    """`ClassName.CONST` for every constant on a class C# names."""
    found = set()
    for filename in os.listdir(os.path.join(ADDON, "models")):
        if filename.endswith(".gd"):
            src = read(os.path.join(ADDON, "models", filename))
            owner = re.search(r"^class_name\s+(\w+)", src, re.M)
            if owner:
                found.update(f"{owner.group(1)}.{c}" for c in re.findall(r"^const\s+([A-Z][A-Z0-9_]*)\b", src, re.M))
    return found


@functools.cache
def classes_named_in_cs():
    """Classes C# has a name for: every model that gets a wrapper, plus the hand-written ones."""
    named = set()
    for filename in os.listdir(os.path.join(ADDON, "models")):
        if filename.endswith(".gd"):
            found = re.search(r"^class_name\s+(\w+)", read(os.path.join(ADDON, "models", filename)), re.M)
            if found:
                named.add(found.group(1))
    return named


def global_constants():
    """`ClassName.CONST` -> its literal, across every .gd file in the addon.

    A default like `reason: String = FlockAnalyticsSession.REASON_MANUAL` is a
    perfectly ordinary GDScript signature and the generator used to emit it into
    C# verbatim, naming a type that does not exist there. That is invalid C#
    caught only by the compiler, and only if something happens to build the
    bindings — every generator gate stayed green. The same silence C1 closed in
    four other places.

    Same-file constants are resolved by `constants(src)`; this covers the other
    direction, where a provider's signature points at a core class's vocabulary.
    """
    global _GLOBAL_CONSTS
    if _GLOBAL_CONSTS is not None:
        return _GLOBAL_CONSTS

    # A constant on a class C# already has a name for must NOT be inlined -- see the note below.
    named_in_cs = classes_named_in_cs()

    _GLOBAL_CONSTS = {}
    for folder, _, files in os.walk(ADDON):
        for filename in files:
            if not filename.endswith(".gd"):
                continue
            src = read(os.path.join(folder, filename))
            found = re.search(r"^class_name\s+(\w+)", src, re.M)
            if not found:
                continue
            owner = found.group(1)
            # [The narrowing that matters.] A constant on a class C# can NAME is
            # left alone, because inlining it loses two things: the reason the
            # value is what it is (`FlockLeaderboardWindow.LIVE` explains an
            # empty string that `""` cannot), and the coupling -- change the
            # GDScript constant and a named default follows, while an inlined one
            # silently keeps the old value until someone regenerates. Only a
            # constant C# has no way to say gets flattened to its literal.
            #
            # Caught by reading the diff: the first version of this inlined
            # `FlockLeaderboardWindow.LIVE` into `""`, which was correct and
            # worse.
            if owner in named_in_cs:
                continue
            for m in re.finditer(r'^const\s+(\w+)\s*:=\s*("[^"]*"|-?[\d.]+|true|false)\s*$',
                                 src, re.M):
                _GLOBAL_CONSTS[f"{owner}.{m.group(1)}"] = m.group(2)
    return _GLOBAL_CONSTS


def params_of(raw, consts, function=""):
    """GDScript parameter list -> (C# signature, call arguments)."""
    sig, args = [], []
    for part in [p.strip() for p in raw.split(",") if p.strip()]:
        default = None
        if "=" in part:
            part, default = part.split("=", 1)
            part, default = part.strip(), default.strip()
            # Same file first, then the rest of the addon. Unresolved, a dotted
            # default would be emitted as a C# identifier that does not exist.
            default = consts.get(default, global_constants().get(default, default))
        pname, _, ptype = part.partition(":")
        pname, ptype = pname.strip(), ptype.strip()
        cs, _ = (ptype, "") if ptype in INPUT_MODELS else SCALARS.get(ptype, ("Variant", ""))
        name = camel(pname)
        arg = f"{ptype}.ToVariant({name})" if ptype in INPUT_MODELS else name
        if (function, pname) in VARIANT_PARAMS:
            cs = VARIANT_PARAMS[(function, pname)]
            arg = f"{name} == null ? default : (Variant){name}"
        # A parameter that may be left null says so, for a game that turns nullable warnings on.
        nullable = default is not None and (default == "null" or default in CONTAINER_DEFAULTS) and cs not in VALUE_TYPES
        entry = f"{cs}{'?' if nullable else ''} {name}"
        if default is not None:
            dotted = re.match(r"^([A-Za-z_]\w*)(\.\w+)+$", str(default))
            not_a_number = cs in (SCALARS["int"][0], SCALARS["float"][0]) and not dotted and \
                not re.fullmatch(r"-?\d+(\.\d+)?([eE][-+]?\d+)?", str(default))
            if (dotted and str(default) not in csharp_constants()) or not_a_number:
                # A dotted symbol that is not a constant on a class C# names, or a number C#
                # cannot read (`5.`, `INF`): emitting it does not compile. Recorded so --strict
                # refuses instead of the compiler finding it later. A constant C# does name
                # (FlockLeaderboardWindow.LIVE) stays dotted on purpose.
                UNRESOLVED_DEFAULTS.append((pname, str(default)))
            if default in CONTAINER_DEFAULTS:
                cs_default, empty = CONTAINER_DEFAULTS[default]
                entry += f" = {cs_default}"
                arg = f"{name} ?? {empty}"
            else:
                entry += f" = {literal(cs, default)}"
        sig.append(entry)
        args.append(arg)
    return ", ".join(sig), args


@functools.cache
def gdscript_names():
    """The public names of the addon's GDScript: methods that answer a FlockRequest (C# adds Async), other
    methods, and members, so a doc can name each as C# does."""
    names = {"async": set(), "methods": set(), "members": set()}
    for folder in ("models", "providers"):
        for filename in os.listdir(os.path.join(ADDON, folder)):
            if not filename.endswith(".gd"):
                continue
            src = read(os.path.join(ADDON, folder, filename))
            for m in FUNC.finditer(src):
                if not m.group(1).startswith("_"):
                    names["async" if m.group(3) == "FlockRequest" else "methods"].add(m.group(1))
            names["members"].update(v for v in re.findall(r"^var ([a-z][a-z0-9_]*)\b", src, re.M))
    return names


def cs_method(name, owner=""):
    """A GDScript method's C# name: an SDK call that answers a FlockRequest ends in Async."""
    sdk = not owner or owner.startswith("Flock") or owner in {pascal(p) for p, _, _, _ in PROVIDERS}
    return pascal(name) + ("Async" if sdk and name in gdscript_names()["async"] else "")


def cs_name(kind, name):
    """[member x], [method Class.x], [signal x] or [constant x] as C# names it."""
    owner, _, last = name.rpartition(".")
    if kind == "constant":
        return name  # doc_block turns RelayMode.X into FlockRelayMode.X
    if owner == "Flock":
        owner = "FlockClient"
    converted = cs_method(last, owner) if kind == "method" else pascal(last)
    return f"{owner}.{converted}" if owner else converted


def cs_call(m):
    """`call()` or `Class.call()` in prose, when it is one of the SDK's own methods."""
    owner, name = m.group(1), m.group(2)
    providers = {member for member, _, _, _ in PROVIDERS}
    if owner in providers:
        owner = pascal(owner)
    elif owner and not owner[0].isupper():
        return m.group(0)  # a variable of the game's, such as multiplayer.multiplayer_peer.close()
    if name not in gdscript_names()["async"] and name not in gdscript_names()["methods"]:
        return m.group(0)
    return f"{owner + '.' if owner else ''}{cs_method(name, owner or '')}()"


def doc_block(doc, indent="        "):
    """Godot doc markup -> C# XML doc.

    Escaping happens first and tag insertion second, so a `<` in the prose cannot be mistaken for
    markup. GDScript [codeblock] examples are dropped outright rather than translated: an example in
    the wrong language is worse than none.
    """
    if not doc:
        return ""

    text = re.sub(r"\[codeblock\].*?\[/codeblock\]", "", doc, flags=re.S)
    text = text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")

    text = re.sub(r"\[param (\w+)\]", lambda m: '<paramref name="%s"/>' % camel(m.group(1)), text)
    # Every name a reference gives is the one C# calls it, as the facade names it.
    text = re.sub(r"\[(member|method|constant|signal) ([\w.]+)\]", lambda m: "<c>%s</c>" % cs_name(m.group(1), m.group(2)), text)
    text = re.sub(r"\bFlock\.([a-z_]+)\b", lambda m: "FlockClient." + pascal(m.group(1)), text)
    text = text.replace("MultiplayerAPI", "MultiplayerApi")
    text = re.sub(r"\b(?:(\w+)\.)?([a-z][a-z0-9_]*)\(\)", cs_call, text)
    text = re.sub(r"\b(Flock\w+)\.([a-z][a-z0-9_]*)\b(?!\()", lambda m: "%s.%s" % (m.group(1), pascal(m.group(2)))
                  if m.group(2) in gdscript_names()["members"] else m.group(0), text)
    text = re.sub(r"\b(\w+\.)?RelayMode\.([A-Z_]+)\b", lambda m: "FlockRelayMode." + pascal(m.group(2).lower()), text)
    text = re.sub(r"\[code\](.*?)\[/code\]", r"<c>\1</c>", text, flags=re.S)
    text = text.replace("[b]", "<b>").replace("[/b]", "</b>")
    text = text.replace("[i]", "<i>").replace("[/i]", "</i>")
    # GDScript's lowercase built-in types, named as C# sees them.
    text = re.sub(r"\[(int|float|bool)\]",
                  lambda m: "<c>%s</c>" % {"int": "long", "float": "double", "bool": "bool"}[m.group(1)], text)
    # A bare [Thing] is a type reference; only emit a cref for names this facade actually defines.
    text = re.sub(r"\[([A-Z]\w*)\]",
                  lambda m: '<see cref="%s"/>' % m.group(1) if m.group(1).startswith("Flock")
                  else "<c>%s</c>" % m.group(1), text)
    text = re.sub(r"`([^`]+)`", r"<c>\1</c>", text)

    paragraphs = [" ".join(p.split()) for p in re.split(r"\n\s*\n", text) if p.strip()]
    if not paragraphs:
        return ""

    out = ["%s/// <summary>%s</summary>" % (indent, paragraphs[0])]
    if len(paragraphs) > 1:
        out.append("%s/// <remarks>" % indent)
        for para in paragraphs[1:]:
            out.append("%s/// <para>%s</para>" % (indent, para))
        out.append("%s/// </remarks>" % indent)
    return "\n".join(out) + "\n"


def emit_provider(member, class_name, filename, blurb, report):
    src = read(os.path.join(ADDON, "providers", filename))
    consts = constants(src)
    index = {m.group(1): (doc_above(src, m.start()), body) for m, body in bodies(src)}

    out = [HEADER]
    out.append(f"    /// <summary>{blurb}</summary>\n")
    out.append(f"    /// <remarks>Reached as <see cref=\"FlockClient.{pascal(member)}\"/>.</remarks>\n")
    # The GDScript class name verbatim, NOT one derived from the member: `game`, `shop` and
    # `game_config` would each collide with a MODEL of that name and silently overwrite it.
    out.append(f"    public sealed partial class {class_name}\n    {{\n")
    out.append("        private readonly GodotObject _provider;\n\n")
    out.append(f"        internal {class_name}(GodotObject provider) => _provider = provider;\n")
    out.append("\n        /// <summary>Whether this facade speaks to <paramref name=\"provider\"/>, not one an earlier initialize built.</summary>\n")
    out.append("        internal bool Wraps(GodotObject provider) =>\n"
               "            GodotObject.IsInstanceValid(_provider) && _provider.GetInstanceId() == provider.GetInstanceId();\n")
    provider_consts = emit_constants(src, where=f"providers/{filename}")
    if provider_consts:
        out.append("\n")
        out.append(provider_consts)

    for m, body in bodies(src):
        name, raw, ret = m.group(1), m.group(2), m.group(3)
        if name.startswith("_") or (class_name, name) in HAND_WRITTEN_MEMBERS:
            continue
        doc = doc_above(src, m.start())
        sig, args = params_of(raw, consts, name)
        call_args = "".join(f", {a}" for a in args)

        if ret == "FlockRequest":
            done = resolve(name, doc, body, index)
            report.append((f"{member}.{name}", done.kind or "(no value)", done.source))
            if done.is_array:
                ROOTS.add(done.element)
            elif done.kind.startswith("Flock"):
                ROOTS.add(done.kind)
            typed = maybe_null(cs_type(done), doc)
            out.append("\n")
            out.append(doc_block(doc))
            # Cancellation reaches GDScript's own `cancel()`, so a C# caller has the same control a
            # GDScript one has over a handle — which the facade otherwise hides by awaiting internally.
            token_sig = (sig + ", " if sig else "") + "CancellationToken cancellationToken = default"
            if typed:
                out.append(f"        public async Task<FlockResult<{typed}>> {pascal(name)}Async({token_sig})\n")
                out.append("        {\n")
                out.append(f"            GodotObject handle = _provider.Call(\"{name}\"{call_args}).AsGodotObject();\n")
                out.append(f"            return new FlockResult<{typed}>(\n")
                out.append(f"                await FlockRequestAwaiter.AwaitAsync(handle, cancellationToken),\n")
                out.append(f"                {converter(done)});\n")
                out.append("        }\n")
            else:
                out.append(f"        public async Task<FlockResult> {pascal(name)}Async({token_sig})\n")
                out.append("        {\n")
                out.append(f"            GodotObject handle = _provider.Call(\"{name}\"{call_args}).AsGodotObject();\n")
                out.append("            return new FlockResult(\n")
                out.append("                await FlockRequestAwaiter.AwaitAsync(handle, cancellationToken));\n")
                out.append("        }\n")
        elif ret in SCALARS:
            cs, reader = SCALARS[ret]
            out.append("\n")
            out.append(doc_block(doc))
            suffix = f".{reader}" if reader else ""
            if sig:
                out.append(f"        public {cs} {pascal(name)}({sig}) =>\n")
                out.append(f"            _provider.Call(\"{name}\"{call_args}){suffix};\n")
            else:
                # A zero-argument reader of state is a PROPERTY in C#, not a method. This does not cost
                # the cross-language identity the constants keep: a method name is already transformed
                # (`player_id` -> `PlayerId`), so the parentheses buy nothing and only read wrong.
                out.append(f"        public {cs} {pascal(name)} =>\n")
                out.append(f"            _provider.Call(\"{name}\"){suffix};\n")
        elif ret == "void":
            out.append("\n")
            out.append(doc_block(doc))
            out.append(f"        public void {pascal(name)}({sig}) => _provider.Call(\"{name}\"{call_args});\n")
        elif ret.startswith("Flock"):
            # A model read straight off local state — `session_summary()`, or null when there is none.
            ROOTS.add(ret)
            out.append("\n")
            out.append(doc_block(doc))
            model = f"FlockConvert.Model(_provider.Call(\"{name}\"{call_args}), o => {wrap(ret)})"
            if sig:
                out.append(f"        public {ret}? {pascal(name)}({sig}) =>\n            {model};\n")
            else:
                out.append(f"        public {ret}? {pascal(name)} =>\n            {model};\n")

        else:
            # The third silence, alongside an unexpressible MEMBER and an unlisted
            # PROVIDER. A public provider method returning something other than a
            # FlockRequest or void used to be skipped with no trace, so a genuinely
            # new return type removed the method from C# while every gate stayed
            # green. Ledger it, so it fails --strict instead of vanishing.
            DROPPED.append((f"providers/{filename}", f"{name}()", ret))
    statics = emit_statics(src, f"res://addons/flock/providers/{filename}")
    if statics:
        out.append("\n")
        out.append(statics)
    out.append("    }\n}\n")
    return "".join(out)


def emit_model(path):
    src = read(path)
    name_match = CLASS_NAME.search(src)
    if not name_match:
        return None, None
    name = name_match.group(1)

    # A model wrapper reaches its properties and methods through the GodotObject a response carried
    # (statics go through the script), so a class nothing hands to C# is a public type nobody can obtain. It still
    # GENERATES and still COMPILES, which is why the other gates cannot see it.
    #
    # This used to be a HEURISTIC — "has a wire constructor or an instance method" — and it passed a
    # class it should have failed: FlockNotificationWatermark, internal state with both, published as
    # a C# type nobody could reach, whose microsecond key the wrapper truncated to int. Reachability
    # is now computed from what C# can actually obtain (reachable_models); this only records edges.
    EDGES.setdefault(name, set())

    out = [HEADER]
    long_lived = name in LONG_LIVED
    doc = class_doc(src, name_match)
    if long_lived:
        doc += ("\n\n[b]In C#[/b], one object stands for each one, so every call that answers it answers the same"
                " object; its properties read it as it is now, and its events are its signals. As in GDScript, a"
                " handler does not keep it alive: the SDK holds it while it is the player's, and the game after that;"
                " a handler that is a method of a node that was freed is dropped, and a handler that throws does not stop"
                " the others. A list property builds a new array on each read.")
    # A GDScript enum becomes a C# enum beside the class, named Flock + the enum: nested, it could not share
    # its name with the property that holds it (FlockMultiplayerSession.RelayMode, a FlockRelayMode).
    enums = {}
    for m in ENUM.finditer(src):
        enum_name = "Flock" + m.group(1)
        enums[m.group(1)] = enum_name
        out.append(doc_block(doc_above(src, m.start()), indent="    "))
        out.append(f"    public enum {enum_name}\n    {{\n")
        if "=" in m.group(2):
            sys.exit(f"{path}: enum {m.group(1)} sets a value by hand; the generator numbers values in order, so it cannot express it")
        for value, (value_doc, value_name) in enumerate(ENUM_VALUE.findall(m.group(2))):
            out.append(doc_block("\n".join(line.strip()[2:].strip() for line in value_doc.strip().split("\n") if line.strip()),
                                 indent="        "))
            out.append(f"        {pascal(value_name.lower())} = {value},\n")
        out.append("    }\n\n")
    out.append(doc_block(doc, indent="    "))
    out.append(f"    public sealed partial class {name}\n    {{\n")
    out.append("        private readonly GodotObject _handle;\n")
    model_consts = emit_constants(src, where=os.path.basename(path))
    if model_consts:
        out.append("\n")
        out.append(model_consts)

    # (doc, C# type, C# name, how to read the member off the GodotObject `{h}`), or a ready declaration.
    props = []
    read_at = {m.start() for m in VAR.finditer(src)}
    for line in VAR_LINE.finditer(src):
        if line.start() not in read_at:
            DROPPED.append((os.path.basename(path), f"var {line.group(1)}", "a declaration the generator cannot read"))
    for m in VAR.finditer(src):
        pname, ptype = m.group(1), m.group(2)
        if pname.startswith("_") or (name, pname) in HAND_WRITTEN_MEMBERS:
            continue
        doc = doc_above(src, m.start())
        get = f'{{h}}.Get("{pname}")'
        nullable = NULLABLE_NUMBER.match(doc) if ptype == "Variant" else None
        if nullable:
            cs, reader = NULLABLE[nullable.group(1)]
            props.append((doc, cs, pascal(pname), f"FlockConvert.{reader}({get})"))
        elif ptype in SCALARS:
            cs, reader = SCALARS[ptype]
            filled = re.search(LIST_FILL.format(member=re.escape(pname)), src) if ptype == "Array" else None
            if filled:
                UNTYPED_MODEL_LISTS.append((os.path.basename(path), pname, filled.group(1)))
            suffix = f".{reader}" if reader else ""
            props.append((doc, cs, pascal(pname), get + suffix))
        elif ptype in enums and long_lived:
            # A setting the game sets on a kept object (a session's relay_mode): written on the object itself.
            cs_enum = enums[ptype]
            props.append((doc, f"        public {cs_enum} {pascal(pname)}\n        {{\n"
                          f"            get => _handle == null ? default : ({cs_enum})_handle.Get(\"{pname}\").AsInt64();\n"
                          f"            set => _handle?.Set(\"{pname}\", (long)value);\n        }}", None, None))
        elif ptype.startswith("Flock"):
            EDGES[name].add(ptype)
            # A model the doc says may be missing is marked so, for a game that turns nullable warnings on.
            props.append((doc, ptype + ("?" if re.search(r"\bnull\b", doc) else ""), pascal(pname),
                          f"FlockConvert.Model({get}, o => {wrap(ptype)})"))
        elif TYPED_ARRAY.match(ptype):
            # `Array[FlockLeaderboardRefusal]` and friends. Missing this dropped the refusals from
            # FlockCommandResult entirely — C# could ask WHETHER a board refused and never which one.
            element = TYPED_ARRAY.match(ptype).group(1)
            EDGES[name].add(element)
            props.append((doc, f"{element}[]", pascal(pname), f"FlockConvert.Array({get}, o => {wrap(element)})"))
        else:
            DROPPED.append((os.path.basename(path), f"var {pname}", ptype))

    for doc, cs, cs_name, read_member in props:
        out.append("\n")
        out.append(doc_block(doc))
        if read_member is None:
            out.append(cs + "\n")
        elif long_lived:
            # The SDK keeps this object up to date, so C# reads it as it is now, never a copy.
            out.append(f"        public {cs} {cs_name} => {read_member.format(h='_handle')};\n")
        else:
            out.append(f"        public {cs} {cs_name} {{ get; }}\n")

    signals = signal_list(src, os.path.basename(path)) if long_lived else []
    for signal, payloads, _ in signals:
        if len(payloads) > 1:
            DROPPED.append((os.path.basename(path), f"signal {signal}", "more than one payload"))
    signals = [entry for entry in signals if len(entry[1]) <= 1]
    for signal, payloads, doc in signals:
        for _, cs in payloads:
            if cs.startswith("Flock"):
                EDGES[name].add(cs)
        out.append("\n")
        out.append(doc_block(doc))
        types = ", ".join(maybe_null(cs, doc) for _, cs in payloads)
        out.append(f"        public event {'Action' if not payloads else f'Action<{types}>'} {pascal(signal)};\n")

    if long_lived:
        # One wrapper per object, so handlers stay on the object the game holds. Each signal reaches its
        # event through a weak reference: a handler never keeps the object alive, as in GDScript.
        out.append(f"\n        private static readonly System.Runtime.CompilerServices.ConditionalWeakTable<GodotObject, {name}> Wrappers = new();\n")
        out.append(f"\n        internal static {name} For(GodotObject handle) => Wrappers.GetValue(handle, h => new {name}(h));\n")
        out.append(f"\n        private {name}(GodotObject handle)\n        {{\n")
        out.append("            _handle = handle;\n")
        for signal, payloads, _ in signals:
            if not payloads:
                relay = f"self => FlockConvert.Raise(ref self.{pascal(signal)}, handler => handler())"
            else:
                pname, cs = payloads[0]
                relay = (f"({name} self, Variant {camel(pname)}) => "
                         f"FlockConvert.Raise(ref self.{pascal(signal)}, handler => handler({payload_reader(camel(pname), cs)}))")
            out.append(f'            handle.Connect("{signal}", FlockConvert.Weakly(this, {relay}));\n')
        out.append("        }\n")
    else:
        out.append(f"\n        internal {name}(GodotObject handle)\n        {{\n")
        out.append("            _handle = handle;\n")
        out.append("            if (handle == null)\n            {\n                return;\n            }\n")
        for _, _, cs_name, read_member in props:
            if read_member is not None:
                out.append(f"            {cs_name} = {read_member.format(h='handle')};\n")
        out.append("        }\n")

    for m, _ in bodies(src):
        mname, raw, ret = m.group(1), m.group(2), m.group(3)
        if mname.startswith("_") or (name, mname) in HAND_WRITTEN_MEMBERS:
            continue
        sig, args = params_of(raw, {}, mname)
        call_args = "".join(f", {a}" for a in args)

        if ret == "FlockRequest":
            # A call on a long-lived object the SDK hands out (FlockParty.leave()): awaited like a
            # provider's, never wrapped as a model -- C# has no FlockRequest type. An unresolved one
            # is ledgered so --strict fails instead of emitting an untyped Task.
            done = resolve(mname, doc_above(src, m.start()), "", {})
            if not done.kind and done.source == "default":
                DROPPED.append((os.path.basename(path), f"func {mname}", "FlockRequest without 'Completes with'"))
                continue
            if done.kind.startswith("Flock") and not done.is_array:
                EDGES[name].add(done.kind)
            typed = maybe_null(cs_type(done), doc_above(src, m.start()))
            token_sig = (sig + ", " if sig else "") + "CancellationToken cancellationToken = default"
            out.append("\n")
            out.append(doc_block(doc_above(src, m.start())))
            result = f"FlockResult<{typed}>" if typed else "FlockResult"
            out.append(f"        public async Task<{result}> {pascal(mname)}Async({token_sig})\n")
            out.append("        {\n")
            out.append(f"            GodotObject handle = _handle.Call(\"{mname}\"{call_args}).AsGodotObject();\n")
            out.append(f"            return new {result}(\n")
            out.append("                await FlockRequestAwaiter.AwaitAsync(handle, cancellationToken)"
                       + (f",\n                {converter(done)});\n" if typed else ");\n"))
            out.append("        }\n")
            continue
        if ret in SCALARS:
            cs, reader = SCALARS[ret]
            suffix = f".{reader}" if reader else ""
            body = f"_handle == null ? default : _handle.Call(\"{mname}\"{call_args}){suffix}"
        elif ret.startswith("Flock"):
            EDGES[name].add(ret)
            # A lookup that answers a model — `ban_for(feature)`, `find_item(id)`. Skipping these
            # meant a C# caller could see that a player was banned but not from what. Null when there is none.
            cs = ret + "?"
            body = (f"_handle == null ? null : FlockConvert.Model("
                    f"_handle.Call(\"{mname}\"{call_args}), o => {wrap(ret)})")
        elif TYPED_ARRAY.match(ret):
            element = TYPED_ARRAY.match(ret).group(1)
            EDGES[name].add(element)
            cs = f"{element}[]"
            body = (f"_handle == null ? System.Array.Empty<{element}>() : FlockConvert.Array("
                    f"_handle.Call(\"{mname}\"{call_args}), o => {wrap(element)})")
        elif ret == "void":
            # A model method that CHANGES the model rather than reporting it --
            # `attribute_to(player_id)`. The provider emitter has understood void
            # since it was written; this one did not, so such a method was
            # dropped with a ledger entry and no C# counterpart. The same silence
            # C1 closed in three other places, one level further in.
            cs = "void"
            body = f'_handle?.Call("{mname}"{call_args})'
        else:
            DROPPED.append((os.path.basename(path), f"func {mname}", ret))
            continue

        out.append("\n")
        out.append(doc_block(doc_above(src, m.start())))
        # Same rule as the providers: a zero-argument reader of state is a property, not a method.
        # These are overwhelmingly predicates — HasWallet, IsBanned, HasMore — and reading them with
        # empty parentheses is the single thing that made the generated surface look un-C#.
        # A void member is ALWAYS a method: C# has no void property, so the
        # zero-argument-reader rule cannot apply to one. Emitting it as a
        # property is not valid C# and fails the build.
        # A conversion (`to_dictionary`) is a method too, as .NET's own ToString and ToArray are: it
        # builds something new on every call rather than reading state.
        if sig:
            out.append(f"        public {cs} {pascal(mname)}({sig}) =>\n")
        elif cs == "void" or mname.startswith("to_"):
            out.append(f"        public {cs} {pascal(mname)}() =>\n")
        else:
            out.append(f"        public {cs} {pascal(mname)} =>\n")
        out.append(f"            {body};\n")

    model_statics = emit_statics(src, "res://addons/flock/models/" + os.path.basename(path))
    if model_statics:
        out.append("\n")
        out.append(model_statics)
    out.append("    }\n}\n")
    return name, "".join(out)


def emit_client():
    out = [HEADER]
    out.append("    public static partial class FlockClient\n    {\n")
    for member, class_name, _, _ in PROVIDERS:
        out.append(f"        private static {class_name} _{camel(member)};\n")
    for member, class_name, _, blurb in PROVIDERS:
        out.append(f"\n        /// <summary>{blurb}</summary>\n")
        # Checked on every read: initialize() builds new providers, and a facade kept from an
        # earlier one would answer every call as belonging to an earlier client.
        field = f"_{camel(member)}"
        out.append(f"        public static {class_name} {pascal(member)}\n        {{\n            get\n            {{\n")
        out.append(f"                GodotObject current = Provider(\"{member}\");\n")
        out.append(f"                if ({field} == null || !{field}.Wraps(current))\n                {{\n")
        out.append(f"                    {field} = new {class_name}(current);\n                }}\n")
        out.append(f"                return {field};\n            }}\n        }}\n")
    out.append('''
        private static FlockEvents _events;

        /// <summary>What the SDK announces. See <see cref="FlockEvents"/>.</summary>
        public static FlockEvents Events =>
            _events ??= new FlockEvents(Hub());

        /// <summary>Starts the SDK from the config resource a project authored.</summary>
        /// <remarks>
        /// This is the path a project takes once <c>flock_config.tres</c> exists — and that file is
        /// what the editor tooling writes, so a resolved game version reaches the game without anyone
        /// pasting an id. Answers a named error rather than throwing when the file is not there.
        /// </remarks>
        public static FlockResult Initialize() =>
            Initialize(FlockConfig.Load());

        /// <summary>Starts the SDK from a config built in code.</summary>
        public static FlockResult Initialize(FlockConfig config)
        {
            if (config == null)
            {
                return FlockResult.Failed(
                    FlockError.NOT_INITIALIZED,
                    "No config was given, so Flock was not initialized.",
                    $"Author {ConfigPath} in Project > Tools > Flock, or build a config with FlockConfig.Create().");
            }
            return new FlockResult(Client().Call("initialize", config.Resource).AsGodotObject());
        }
''')
    out.append("\n        /// <summary>Drops the cached facades. Called when the autoload goes away.</summary>\n")
    out.append("        private static partial void ResetProviders()\n        {\n")
    for member, _, _, _ in PROVIDERS:
        out.append(f"            _{camel(member)} = null;\n")
    # The events wrapper holds the OLD hub and its connections; keeping it would leave a game
    # subscribed to signals nothing raises any more.
    out.append("            _events = null;\n")
    out.append("        }\n    }\n}\n")
    return "".join(out)


# ── constants, config and events ─────────────────────────────────────────────

# `const NAME := "value"` and `const NAME: Type = value`. Only SCREAMING_CASE, which is what this
# codebase uses for the wire vocabularies a caller actually compares against.
PUBLIC_CONST = re.compile(r"^const ([A-Z][A-Z0-9_]*)\s*(?::\s*(\w+)\s*)?:?=\s*(.+?)\s*$", re.M)

# Every @export form the config uses, each followed by the var on the same line.
EXPORT_VAR = re.compile(r"^@export(?:_range\([^)]*\)|_dir|_global_file|_file\([^)]*\))?\s+"
                        r"var (\w+)\s*:\s*(\w+)\s*=\s*(.+?)\s*$", re.M)
# Any @export setting, read or not: one EXPORT_VAR cannot read (another @export form, an untyped var)
# is ledgered rather than skipped.
EXPORT_LINE = re.compile(r"^@export(?!_group|_subgroup|_category)\w*\b.*$", re.M)

SIGNAL = re.compile(r"^signal (\w+)(?:\((.*?)\))?\s*$", re.M)
# Any signal declaration, read or not: one SIGNAL cannot read (a trailing comment, several lines) is ledgered.
SIGNAL_LINE = re.compile(r"^signal\b.*$", re.M)


def const_literal(gd_type, value):
    """A GDScript constant value as C#, or (None, None) when it is not a simple literal."""
    value = value.split("#")[0].strip()
    if value.startswith('"') and value.endswith('"'):
        return "string", value
    if re.fullmatch(r"-?\d+", value):
        return SCALARS["float" if gd_type == "float" else "int"][0], value
    if re.fullmatch(r"-?\d+\.\d+", value):
        return SCALARS["float"][0], value
    if value in ("true", "false"):
        return "bool", value
    # A list of string literals — the shape of IMAGE_EXTENSIONS / AUDIO_EXTENSIONS, which exist
    # precisely to be READ by a caller deciding what it can decode. C# has no array `const`, so these
    # become `static readonly`, which is the idiomatic equivalent; the marker says so to the emitter.
    if value.startswith("[") and value.endswith("]"):
        items = [i.strip() for i in value[1:-1].split(",") if i.strip()]
        if items and all(i.startswith('"') and i.endswith('"') for i in items):
            return "string[]:readonly", "{ " + ", ".join(items) + " }"
    return None, None


def emit_constants(src, indent="        ", where="?"):
    """The wire vocabularies, kept under their GDScript names.

    NOT PascalCased, deliberately. These exist to be compared against strings the server sends, and a
    caller reading the GDScript docs should find the same identifier in C#. Casing convention loses to
    identity here.
    """
    out = []
    for m in PUBLIC_CONST.finditer(src):
        name, declared, raw = m.group(1), m.group(2), m.group(3)
        cs_type, literal_value = const_literal(declared, raw)
        if cs_type is None:
            # The fourth silence, alongside an unlisted provider, an inexpressible member and an
            # inexpressible provider return type. A public constant this cannot express used to be
            # skipped with no trace, which is how IMAGE_EXTENSIONS and AUDIO_EXTENSIONS — constants
            # that exist to be READ — were absent from C# while every gate reported success.
            DROPPED.append((where, name, declared or raw[:40]))
            continue
        doc = doc_above(src, m.start())
        if doc:
            out.append(doc_block(doc, indent))
        if cs_type.endswith(":readonly"):
            out.append(f"{indent}public static readonly {cs_type.split(':')[0]} "
                       f"{name} = {literal_value};\n")
        else:
            out.append(f"{indent}public const {cs_type} {name} = {literal_value};\n")
    return "".join(out)



STATIC_FUNC = re.compile(r"^static func ([a-z_][a-z0-9_]*)\(([^)]*)\)\s*->\s*(\w+):", re.M)
# Any public static, read or not: one STATIC_FUNC cannot read (a default with parentheses, a typed
# array return) is ledgered rather than skipped.
STATIC_FUNC_LINE = re.compile(r"^static func ([a-z][a-z0-9_]*)\b.*$", re.M)

# The facade builds models itself, so these are plumbing rather than surface. Excluded by NAME rather
# than by a heuristic, so a new constructor cannot quietly appear on the public C# surface.
CONSTRUCTOR_STATICS = {"from_dict", "from_wire", "list_from", "list_from_wire", "make", "queued", "none", "plain"}


def emit_statics(src, script_path, indent="        "):
    """GDScript's public static helpers, as C# statics.

    Called on the script itself, so C# needs no instance: as instance members they made a caller hold a
    device token to ask which platform this device is.
    """
    out = []
    read_at = {m.start() for m in STATIC_FUNC.finditer(src)}
    for line in STATIC_FUNC_LINE.finditer(src):
        if line.start() not in read_at and line.group(1) not in CONSTRUCTOR_STATICS:
            DROPPED.append((script_path.rsplit("/", 1)[-1], f"static func {line.group(1)}",
                            "a declaration the generator cannot read"))
    for m in STATIC_FUNC.finditer(src):
        name, raw, ret = m.group(1), m.group(2), m.group(3)
        if name.startswith("_") or name in CONSTRUCTOR_STATICS:
            continue
        if ret not in SCALARS:
            # Skipping it with no trace would drop a public helper from C# while every gate stays green.
            DROPPED.append((script_path.rsplit("/", 1)[-1], f"static func {name}", ret))
            continue
        cs, reader = SCALARS[ret]
        suffix = "." + reader if reader else ""
        sig, args = params_of(raw, {})
        call_args = "".join(", " + a for a in args)
        doc = doc_above(src, m.start())
        if doc:
            out.append(doc_block(doc, indent))
        if sig:
            out.append('%spublic static %s %s(%s) =>\n' % (indent, cs, pascal(name), sig))
        else:
            out.append('%spublic static %s %s =>\n' % (indent, cs, pascal(name)))
        out.append('%s    ResourceLoader.Load<Script>("%s").Call("%s"%s)%s;\n\n'
                   % (indent, script_path, name, call_args, suffix))
    return "".join(out)


def emit_config():
    """FlockConfig — a wrapper over the Resource, never a copy of it.

    The resource is what the editor writes and what a project authors in the inspector, so the C# side
    has to read and write THAT rather than keep a parallel set of values that would silently disagree
    with the .tres on disk. Every property goes straight through to the underlying object.
    """
    src = read(os.path.join(ADDON, "core", "config.gd"))
    out = [HEADER]
    out.append("""    /// <summary>How the SDK is configured — the C# view of <c>flock_config.tres</c>.</summary>
    /// <remarks>
    /// <para>A wrapper over the resource, not a copy of it. The same file is what the inspector edits
    /// and what the editor tooling writes, so every property here reads and writes through to it.</para>
    /// <para>Most projects never build one: author <c>res://flock_config.tres</c> and call
    /// <see cref="FlockClient.Initialize()"/>, which loads it. <see cref="Create"/> is for a project
    /// that would rather configure in code, and for tests.</para>
    /// </remarks>
    public sealed partial class FlockConfig
    {
        private const string ScriptPath = "res://addons/flock/core/config.gd";

        /// <summary>The resource itself, for the few places that need to hand it to GDScript.</summary>
        public Resource Resource { get; }

        internal FlockConfig(Resource resource) => Resource = resource;

        /// <summary>Loads the config resource a project authored, or null when there is none.</summary>
        public static FlockConfig Load(string path = FlockClient.ConfigPath)
        {
            if (!ResourceLoader.Exists(path))
            {
                return null;
            }
            Resource resource = ResourceLoader.Load<Resource>(path);
            return resource == null ? null : new FlockConfig(resource);
        }

        /// <summary>A fresh config, carrying the same defaults the inspector would show.</summary>
        public static FlockConfig Create()
        {
            Script script = ResourceLoader.Load<Script>(ScriptPath);
            return new FlockConfig((Resource)script.Call("new").AsGodotObject());
        }

        /// <summary>Whether this config is complete enough to start the SDK.</summary>
        public bool IsValid => Resource.Call("is_valid").AsBool();

        /// <summary>What is missing, or an empty string when nothing is.</summary>
        public string ValidationError => Resource.Call("validation_error").AsString();

""")
    read_at = {m.start() for m in EXPORT_VAR.finditer(src)}
    for line in EXPORT_LINE.finditer(src):
        if line.start() not in read_at:
            DROPPED.append(("config.gd", line.group(0).strip()[:60], "a setting the generator cannot read"))
    for m in EXPORT_VAR.finditer(src):
        name, gd_type, _ = m.group(1), m.group(2), m.group(3)
        if gd_type not in SCALARS:
            DROPPED.append(("config.gd", f"var {name}", gd_type))
            continue
        cs, reader = SCALARS[gd_type]
        suffix = f".{reader}" if reader else ""
        doc = doc_above(src, m.start())
        if doc:
            out.append(doc_block(doc))
        out.append(f"        public {cs} {pascal(name)}\n        {{\n")
        out.append(f"            get => Resource.Get(\"{name}\"){suffix};\n")
        out.append(f"            set => Resource.Set(\"{name}\", Variant.From(value));\n")
        out.append("        }\n\n")
    out.append("    }\n}\n")
    return "".join(out)


# C# type -> the Variant reader that gives it, for every scalar that needs one.
SCALAR_READERS = {cs: reader for cs, reader in SCALARS.values() if reader}


def signal_list(src, where):
    """Every `signal` in a script: (name, [(payload name, C# type)], doc). A payload C# can only see as a
    Variant, or a declaration the pattern cannot read, is ledgered, so --strict refuses it."""
    read_at = {m.start() for m in SIGNAL.finditer(src)}
    for line in SIGNAL_LINE.finditer(src):
        if line.start() not in read_at:
            DROPPED.append((where, line.group(0).strip(), "a signal declaration the generator cannot read"))
    signals = []
    for m in SIGNAL.finditer(src):
        name, params = m.group(1), (m.group(2) or "").strip()
        payloads = []
        for part in [p.strip() for p in params.split(",") if p.strip()]:
            pname, _, ptype = part.partition(":")
            pname, ptype = pname.strip(), ptype.strip()
            cs = ptype if ptype.startswith("Flock") else SCALARS.get(ptype, ("Variant", ""))[0]
            if cs == "Variant":
                VARIANT_SIGNALS.append((name, pname, ptype or "(untyped)"))
            payloads.append((pname, cs))
        signals.append((name, payloads, doc_above(src, m.start())))
    return signals


def payload_reader(variable, cs):
    """The C# expression turning a signal's Variant payload `variable` into its C# type."""
    if cs == "Variant":
        return variable
    if cs in SCALAR_READERS:
        return f"{variable}.{SCALAR_READERS[cs]}"
    return f"FlockConvert.Model({variable}, o => {wrap(cs)})"


def emit_events():
    """FlockEvents — the 17 signals as C# events.

    Every signal is connected once, in the constructor, rather than on first subscription. It costs 17
    Callables and removes the whole class of bug that lazy add/remove plumbing invites. Godot drops a
    connection when either end is freed, so there is nothing to tear down: when the autoload goes, these
    go with it.
    """
    src = read(os.path.join(ADDON, "core", "events.gd"))
    signals = signal_list(src, "events.gd")
    for _, payloads, _ in signals:
        ROOTS.update(cs for _, cs in payloads if cs.startswith("Flock"))

    out = [HEADER]
    out.append("""    /// <summary>What the SDK announces, reached as <see cref="FlockClient.Events"/>.</summary>
    /// <remarks>
    /// <para><b>Prefer <see cref="WhenInitialized"/> over the <c>Initialized</c> event.</b> The SDK's
    /// autoload runs before any other node, so under auto-initialization it is already up before a
    /// game's first <c>_Ready</c> — an ordinary subscription would attach after the fact and never
    /// fire. The two <c>When…</c> methods replay what already happened.</para>
    /// <para>Every signal is connected when this wrapper is built, and the connections die with the
    /// autoload, so there is nothing to unsubscribe for shutdown.</para>
    /// </remarks>
    public sealed partial class FlockEvents
    {
        private readonly GodotObject _hub;

""")
    for name, payloads, doc in signals:
        if doc:
            out.append(doc_block(doc))
        types = ", ".join(cs for _, cs in payloads)
        handler = "Action" if not payloads else f"Action<{types}>"
        out.append(f"        public event {handler} {pascal(name)};\n\n")

    out.append("        internal FlockEvents(GodotObject hub)\n        {\n            _hub = hub;\n")
    for name, payloads, _ in signals:
        prop = pascal(name)
        if not payloads:
            out.append(f'            hub.Connect("{name}", Callable.From(() => FlockConvert.Raise(ref {prop}, handler => handler())));\n')
            continue
        args = ", ".join(f"Variant {camel(p)}" for p, _ in payloads)
        conv = ", ".join(payload_reader(camel(p), cs) for p, cs in payloads)
        out.append(f'            hub.Connect("{name}", Callable.From(({args}) => '
                   f'FlockConvert.Raise(ref {prop}, handler => handler({conv}))));\n')
    out.append("        }\n\n")

    out.append("""        /// <summary>Runs <paramref name="handler"/> when the SDK is up, or now if it already is.</summary>
        public void WhenInitialized(Action handler) =>
            _hub.Call("when_initialized", Callable.From(handler));

        /// <summary>Runs <paramref name="handler"/> if initialization failed, replaying a failure that already happened.</summary>
        public void WhenInitializationFailed(Action<FlockError> handler) =>
            _hub.Call("when_initialization_failed", Callable.From((Variant error) =>
                handler(new FlockError(error.AsGodotObject()))));

        /// <summary>True once the SDK has reported itself initialized.</summary>
        public bool IsInitialized => _hub.Call("is_initialized").AsBool();
    }
}
""")
    return "".join(out)


# ── driver ───────────────────────────────────────────────────────────────────

def stale_outputs(files):
    """Generated files on disk this build no longer emits: a .g.cs, or the .uid beside one.

    --write deletes them and --check fails on them. A check over only the files a build emits let a
    model moved out of models/ keep its committed wrapper while every gate stayed green.
    """
    if not os.path.isdir(OUT_DIR):
        return []
    stale = []
    for name in sorted(os.listdir(OUT_DIR)):
        source = name[:-len(".uid")] if name.endswith(".g.cs.uid") else name
        if source.endswith(".g.cs") and source not in files:
            stale.append(name)
    return stale


def reachable_models():
    """Every model C# can obtain an instance of: a root, or anything a reachable model hands on."""
    seen, stack = set(), list(ROOTS)
    while stack:
        current = stack.pop()
        if current in seen:
            continue
        seen.add(current)
        stack.extend(EDGES.get(current, ()))
    return seen


NARROW_NUMBER = re.compile(r"\b(int|float|Int32|Single)\b|AsInt32|AsSingle|AsFloat32")


def narrow_numbers(files):
    """Generated code lines, comments and string literals aside, that still carry a 32-bit int or float."""
    return [(name, line.strip()) for name, text in sorted(files.items()) for line in text.split("\n")
            if not line.lstrip().startswith("//")
            and NARROW_NUMBER.search(re.sub(r'"[^"]*"', '""', line))]


def build():
    DROPPED.clear()
    VARIANT_SIGNALS.clear()
    UNRESOLVED_DEFAULTS.clear()
    UNREACHABLE.clear()
    UNTYPED_MODEL_LISTS.clear()
    ROOTS.clear()
    EDGES.clear()
    LONG_LIVED.clear()
    for path in os.listdir(os.path.join(ADDON, "models")):
        if path.endswith(".gd") and path not in HAND_WRITTEN_MODELS:
            text = read(os.path.join(ADDON, "models", path))
            if SIGNAL_LINE.search(text) and CLASS_NAME.search(text):
                LONG_LIVED.add(CLASS_NAME.search(text).group(1))
    model_files = {}
    report = []
    files = {}
    for member, class_name, filename, blurb in PROVIDERS:
        files[f"{class_name}.g.cs"] = emit_provider(member, class_name, filename, blurb, report)
    for path in sorted(os.listdir(os.path.join(ADDON, "models"))):
        if not path.endswith(".gd") or path in HAND_WRITTEN_MODELS:
            continue
        name, text = emit_model(os.path.join(ADDON, "models", path))
        if name:
            files[f"{name}.g.cs"] = text
            model_files[name] = path
    files["FlockClient.Providers.g.cs"] = emit_client()
    files["FlockConfig.g.cs"] = emit_config()
    files["FlockEvents.g.cs"] = emit_events()
    # After every emitter has run, so every root and edge is recorded.
    reachable = reachable_models()
    for name, filename in sorted(model_files.items()):
        if name not in reachable:
            UNREACHABLE.append((filename, name))
    return files, report


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--write", action="store_true")
    ap.add_argument("--check", action="store_true",
                    help="fail when the committed output no longer matches the source")
    ap.add_argument("--report", action="store_true")
    ap.add_argument("--strict", action="store_true",
                    help="fail when any method's completion type could not be resolved")
    args = ap.parse_args()

    files, report = build()

    # --check alone cannot catch this. A newly added method whose completion type is unresolvable
    # still generates cleanly — as an untyped FlockResult — so regenerating makes --check pass while
    # the C# surface has quietly lost a model. This is the half that notices.
    if args.strict:
        # The third kind of silence, and the only one that compiles cleanly AND passes every other
        # gate: a wrapper nobody can obtain a handle for. Found by running the binding, not by
        # building it, so it is checked here rather than trusted to surface on its own.
        if UNREACHABLE:
            print("These models are unreachable from anything C# can obtain — no provider result, no event")
            print("payload, and no member of a reachable model hands one out:")
            for filename, class_name in UNREACHABLE:
                print(f"    {filename:<28} {class_name}")
            print("")
            print("Internal state belongs outside models/ (core/ is not published). A helper C# needs without")
            print("a handle is hand-written instead: add its file to HAND_WRITTEN_MODELS.")
            return 1

        if UNTYPED_MODEL_LISTS:
            print("These members hold models but are declared as a bare Array, so C# gets an untyped")
            print("Godot.Collections.Array — it can count the entries and read none of them:")
            for filename, member, element in UNTYPED_MODEL_LISTS:
                print(f"    {filename:<28} {member:<18} -> Array[{element}]")
            print("")
            print("Declare the member as the typed array, and have its list builder return one.")
            return 1

        # The other kind of silence. A completion type the generator cannot resolve at least emits an
        # untyped result; a MEMBER whose type it cannot express emits nothing at all, which is how the
        # leaderboard refusals reached C# as an absence while every gate stayed green.
        # The third kind of silence, and the widest. A model or a member the
        # generator cannot express is at least SEEN; a provider missing from
        # PROVIDERS is not looked at at all, so it emits no file, drops no
        # member, and leaves every other gate green while an entire surface is
        # absent from C#. Found by C1, whose provider generated nothing while
        # --strict reported success.
        unlisted = _unlisted_providers()
        if unlisted:
            print("These provider files are not in PROVIDERS, so C# never sees them at all:")
            for filename in unlisted:
                print(f"    providers/{filename}")
            print("\nAdd a row to PROVIDERS, or name the file in UNLISTED_PROVIDERS to say")
            print("the omission is deliberate.")
            return 1

        if VARIANT_SIGNALS:
            print("These signal payloads reach C# as a bare Variant, so a handler would have to guess its type:")
            for signal_name, pname, ptype in VARIANT_SIGNALS:
                print(f"    {signal_name}({pname}: {ptype})")
            print("\nType the parameter where the signal is declared (core/events.gd or the model in models/): a model, String,"
                  " int, float or bool.")
            return 1

        if UNRESOLVED_DEFAULTS:
            print("These parameter defaults name a class C# does not have, which does not compile:")
            for pname, value in UNRESOLVED_DEFAULTS:
                print(f"    {pname:<24} = {value}")
            print("\nTeach generate_facade.py that constant, or use a literal default.")
            return 1

        # The hand-written bindings hand C# numbers too (FlockError.Status); a loop counter is not one.
        hand_written = {name: re.sub(r"for \(int ", "for (var ", read(os.path.join(OUT_DIR, "..", name)))
                        for name in os.listdir(os.path.join(OUT_DIR, "..")) if name.endswith(".cs")}
        narrow = narrow_numbers({**files, **hand_written})
        if narrow:
            print("These C# binding lines hand a game a 32-bit number, which cuts a GDScript int or float:")
            for name, line in narrow:
                print(f"    {name:<36} {line}")
            print("\nRead the type through SCALARS, which maps int to long and float to double.")
            return 1

        if DROPPED:
            print("These public members have a type the generator cannot express, so C# never sees them:")
            for where, member, gd_type in DROPPED:
                print(f"    {where:<28} {member:<26} : {gd_type}")
            print("\nTeach generate_facade.py that type, or the C# surface silently loses them.")
            return 1

        unresolved = [name for name, _, source in report if source == "default"]
        if unresolved:
            print("These methods have no resolvable completion type, so C# would get an untyped result:")
            for name in unresolved:
                print(f"    {name}")
            print("\nAdd a line to each method's doc comment, e.g.")
            print('    ## Completes with a [FlockPlayerData].')
            print('    ## Completes with an [Array] of [FlockShopItem].')
            print('    ## Completes with nothing.')
            return 1
        print(f"all {len(report)} async methods resolve to a completion type, and every public member is expressible.")
        if not (args.write or args.check or args.report):
            return 0

    if args.report or not (args.write or args.check):
        by_source = {}
        for name, kind, source in report:
            by_source.setdefault(source, []).append((name, kind))
        print(f"{len(report)} async methods\n")
        for source in ("doc", "body", "delegate", "default"):
            rows = by_source.get(source, [])
            label = {
                "doc": "stated in the doc comment (authoritative)",
                "body": "inferred from the body",
                "delegate": "followed through a delegation",
                "default": "UNRESOLVED — emitted as a plain FlockResult, no typed value",
            }[source]
            # "Resolved" and "carries a typed value" are different things, and conflating them hid a
            # parser bug: a doc reading "Completes with null when ..." resolved cleanly to NO value,
            # dropping the model from the signature. Only the C# compiler noticed.
            untyped = sum(1 for _, kind in rows if kind == "(no value)")
            extra = f"   [{untyped} of them carry no typed value]" if untyped else ""
            print(f"{len(rows):>3}  {label}{extra}")
        print()
        for name, kind in by_source.get("default", []):
            print(f"    {name}")
        voids = [n for n, k, _ in report if k == "(no value)"]
        if voids:
            print(f"\n{len(voids)} method(s) deliberately answer no value:")
            for name in voids:
                print(f"    {name}")
        print(f"\n{len(files)} files would be written to {os.path.relpath(OUT_DIR, ROOT)}")
        return 0

    if args.check:
        drift = []
        for name, text in files.items():
            path = os.path.join(OUT_DIR, name)
            current = read(path) if os.path.exists(path) else ""
            if current != text:
                drift.append(name)
                for line in list(difflib.unified_diff(
                        current.split("\n"), text.split("\n"),
                        fromfile=f"committed/{name}", tofile=f"generated/{name}", lineterm=""))[:12]:
                    print(line)
        for name in stale_outputs(files):
            print(f"committed/{name} is no longer generated")
            drift.append(name)
        if drift:
            print(f"\n{len(drift)} generated file(s) differ from what is committed: {', '.join(drift)}")
            print("Run: python Tooling/generate_facade.py --write")
            return 1
        print(f"{len(files)} generated file(s) match the committed output.")
        return 0

    os.makedirs(OUT_DIR, exist_ok=True)
    # The .uid goes with its .cs: left behind, it names a resource that no longer exists, which no
    # build reports.
    for stale in stale_outputs(files):
        os.remove(os.path.join(OUT_DIR, stale))
    for name, text in files.items():
        io.open(os.path.join(OUT_DIR, name), "w", encoding="utf-8", newline="\n").write(text)
    print(f"wrote {len(files)} file(s) to {os.path.relpath(OUT_DIR, ROOT)}")
    unresolved = [n for n, _, s in report if s == "default"]
    if unresolved:
        print(f"{len(unresolved)} method(s) have no typed value — run --report to see them")
    return 0


if __name__ == "__main__":
    sys.exit(main())
