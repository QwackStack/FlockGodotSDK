extends Node

## A leaderboard where each player is just a typed name.
##
## Built for a shared machine: after a match each player types a name and gets a
## score. Every typed name is its own player on the board, and typing the same
## name again continues that player's entry. The board keeps each player's best
## score, so every match's score is written and the server keeps the highest.
##
## [codeblock]
## var recorded: FlockResult = await $NameLeaderboard.record_score("Sara", 1200)
## if not recorded.ok:
##     print(recorded.error.describe())
##
## var top: FlockResult = await $NameLeaderboard.top_scores(10)
## if top.ok:
##     for entry in top.value.items:
##         print(entry.rank, ". ", entry.player_name, "  ", int(entry.score))
## [/codeblock]
##
## [b]Set up in the dashboard first[/b], for the game version the project uses:
## [br]- a player template named [member score_template_name], tagged
## [code]gameplay[/code], with an integer field named [member score_field]
## (default 0). Registering a player creates their row from it.
## [br]- a leaderboard named [member board_name] reading that template and field,
## direction [code]higher[/code], aggregation [code]best[/code].
##
## [b]A name is not a password.[/b] Anyone who types a name plays as that player.
## That suits a booth or a couch; a game with accounts should use email or a
## platform sign-in instead.

## The board the scores land on, as the dashboard names it.
@export var board_name: String = "BestMatchScore"

## The player template holding the score, as the dashboard names it.
@export var score_template_name: String = "MatchScore"

## The field inside that template the board reads.
@export var score_field: String = "Score"

## Starts every device id this sample makes, so a typed name can never match a
## real device's id. The same on every machine on purpose: a name typed on a
## second machine running the same operating system continues the same player.
## (The server matches a device id together with the operating system's name, so
## the same name on another operating system is refused as a name already taken.)
const _TYPED_NAME_DEVICE_PREFIX := "typed-name:"

## Names with a score being recorded right now, lower-cased.
var _names_being_recorded: Dictionary = {}

## Signs in as the player who typed [param typed_name] and records [param score]
## for them. Completes with the result of the write; the board keeps the best.
##
## Names are compared without surrounding spaces and without letter case, so
## "Sara" and " sara " are the same player. The name is shown as first typed.
##
## Safe to call for both players at once: each call signs its player in as a
## local player of their own, so neither changes who the other's calls act for.
## Two calls for the same name take turns, because a player is signed in once on
## a machine. The player signed in through [code]Flock.auth[/code] is left alone,
## unless it is the same player, which this refuses.
func record_score(typed_name: String, score: int) -> FlockResult:
	var trimmed_name := typed_name.strip_edges()
	if trimmed_name.is_empty():
		return FlockResult.failure(FlockError.make(FlockError.INVALID_ARGUMENT,
			"A name is required to record a score.").with_fix("Ask the player to type a name first."))

	var key := trimmed_name.to_lower()
	while _names_being_recorded.has(key):
		await get_tree().process_frame
	_names_being_recorded[key] = true
	var result := await _record_as_local_player(trimmed_name, score)
	_names_being_recorded.erase(key)
	return result


## The best [param count] players on the board, highest first. Completes with a
## [FlockStandings]; each entry carries [member FlockStandingEntry.player_name].
func top_scores(count: int = 10) -> FlockResult:
	return await Flock.leaderboard.get_standings(board_name, 1, count).completed


func _record_as_local_player(trimmed_name: String, score: int) -> FlockResult:
	var local := Flock.add_local_player()
	if local == null:
		return FlockResult.failure(FlockError.make(FlockError.NOT_INITIALIZED,
			"Flock is not initialized yet.").with_fix("Wait for Flock.events.initialized before recording a score."))
	var result := await _record_score(local, trimmed_name, score)
	await Flock.remove_local_player(local).completed
	return result


func _record_score(local: FlockLocalPlayer, typed_name: String, score: int) -> FlockResult:
	var device_id := _TYPED_NAME_DEVICE_PREFIX + typed_name.to_lower()
	var signed_in: FlockResult = await local.auth.login_with_device(device_id).completed
	if not signed_in.ok and signed_in.error_code() == "player.invalid_login_credentials":
		# No player has typed this name yet.
		signed_in = await local.auth.register_with_device(device_id, typed_name).completed
		if not signed_in.ok and signed_in.error_code() == "player.device_already_registered":
			# Both players typed the same new name at once, and the other call
			# registered it first: this is now that same player.
			signed_in = await local.auth.login_with_device(device_id).completed
	if not signed_in.ok:
		return signed_in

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
			"Tag that template 'gameplay' in the dashboard: registering and signing in create a row "
			+ "for every gameplay template."))

	var row: FlockPlayerData = row_read.value
	return await local.commands.update_player_data_field(row.id, score_field, score).completed
