extends Node

## A leaderboard where every score is its own entry, under the player's name and
## a code the game makes up, like "Ahmed#4821".
##
## Built for a booth: after a match each player types a name and gets a score.
## Every recorded score is a new entry, so a second "Ahmed", or the same Ahmed
## playing again, never changes an earlier score. Show the player their entry name
## after the match: the code is what tells two Ahmeds apart, for a prize claim.
##
## [codeblock]
## var recorded: FlockResult = await $NameLeaderboard.record_score("Ahmed", 1200)
## if recorded.ok:
##     print("You are on the board as ", recorded.value)   # "Ahmed#4821"
## else:
##     print(recorded.error.describe())
##
## var top: FlockResult = await $NameLeaderboard.top_scores(10)
## if top.ok:
##     for entry in top.value.items:
##         print(entry.rank, ". ", entry.player_name, "  ", int(entry.score))
## [/codeblock]
##
## [b]Several booths share one board.[/b] Each entry is a new player with an id
## nobody else has, and the server refuses an entry name that is already taken,
## so two booths can never make the same entry: the second picks a new code.
##
## [b]Set up in the dashboard first[/b], for the game version the project uses:
## [br]- a player template named [member score_template_name], tagged
## [code]gameplay[/code], with an integer field named [member score_field]
## (default 0). Registering a player creates their row from it.
## [br]- a leaderboard named [member board_name] reading that template and field,
## direction [code]higher[/code].

## The board the scores land on, as the dashboard names it.
@export var board_name: String = "BestMatchScore"

## The player template holding the score, as the dashboard names it.
@export var score_template_name: String = "MatchScore"

## The field inside that template the board reads.
@export var score_field: String = "Score"

## Starts every device id this sample makes, so an entry can never match a real
## device's id.
const _ENTRY_DEVICE_PREFIX := "board-entry:"

## How many codes to try when the entry name is already taken by another entry.
const _CODE_ATTEMPTS := 5

## Makes up the code shown after the name, 0 to 9999, always written with four
## digits ("#0042"). Replaceable for a test.
var _pick_code: Callable = func() -> int: return randi_range(0, 9999)


## Records [param score] as a new entry for the player who typed [param typed_name].
## Completes with the entry's name on the board, like "Ahmed#0042", as the value.
##
## Safe to call for both players at once, and from several machines at once.
func record_score(typed_name: String, score: int) -> FlockResult:
	var trimmed_name := typed_name.strip_edges()
	if trimmed_name.is_empty():
		return FlockResult.failure(FlockError.make(FlockError.INVALID_ARGUMENT,
			"A name is required to record a score.").with_fix("Ask the player to type a name first."))

	var local := Flock.add_local_player()
	if local == null:
		return FlockResult.failure(FlockError.make(FlockError.NOT_INITIALIZED,
			"Flock is not initialized yet.").with_fix("Wait for Flock.events.initialized before recording a score."))
	var result := await _record_entry(local, trimmed_name, score)
	await Flock.remove_local_player(local).completed
	return result


## The best [param count] entries on the board, highest first. Completes with a
## [FlockStandings]; each entry carries [member FlockStandingEntry.player_name].
func top_scores(count: int = 10) -> FlockResult:
	return await Flock.leaderboard.get_standings(board_name, 1, count).completed


func _record_entry(local: FlockLocalPlayer, typed_name: String, score: int) -> FlockResult:
	var device_id := _ENTRY_DEVICE_PREFIX + Crypto.new().generate_random_bytes(16).hex_encode()
	var entry_name := ""
	var registered: FlockResult = null
	for attempt in _CODE_ATTEMPTS:
		entry_name = "%s#%04d" % [typed_name, _pick_code.call()]
		registered = await local.auth.register_with_device(device_id, entry_name).completed
		if registered.error_code() != "player.name_already_registered":
			break
	if not registered.ok:
		return registered

	var template_read: FlockResult = await local.player.get_template_by_name(score_template_name).completed
	if not template_read.ok:
		return template_read

	var template: FlockPlayerTemplate = template_read.value
	var row_read: FlockResult = await local.player.get_my_data_by_template(template.id).completed
	if not row_read.ok:
		return row_read
	if row_read.value == null:
		return FlockResult.failure(FlockError.make(FlockError.INVALID_ARGUMENT,
			"The player has no '%s' row to hold the score." % score_template_name).with_fix(
			"Tag that template 'gameplay' in the dashboard: registering creates a row for every "
			+ "gameplay template."))

	var row: FlockPlayerData = row_read.value
	var written: FlockResult = await local.commands.update_player_data_field(row.id, score_field, score).completed
	if not written.ok:
		return written
	return FlockResult.success(entry_name)
