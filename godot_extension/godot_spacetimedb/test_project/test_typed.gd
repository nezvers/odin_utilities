extends SceneTree

# Run by the test of the library with a server that has the module `rich` under the name `rich`, after it wrote generated_db.gd from that database's schema
# (godot_spacetimedb/gdscript): the typed calls reach the reducers and the rows come back as objects.

var client: SpacetimeDBClient
var Db: GDScript
var rows := {}                  # table -> its rows, decoded
var subscribed := 0
var results := {}               # request id -> [ok, text]
var updates := []               # [table, the old row, the new one]


func _init() -> void:
	var port := int(OS.get_cmdline_user_args()[0])
	Db = load("res://generated_db.gd")
	client = SpacetimeDBClient.new()
	if Db == null or not client.open("127.0.0.1", port, "rich", ""):
		print("FAIL no script or no connection: ", client.error())
		quit(1)
		return
	Db.cache_all(client)
	Db.subscribe_all(client)
	_wait(func(): return subscribed == Db.TABLES.size())

	var at = Db.PositionData.new()
	at.x = 1.5
	at.y = -2.0
	var circle = Db.CircleData.new()
	circle.radius = 2.5
	var requests := [
		Db.create_player(client, "Ada", 3, ["a", "bc"]),
		Db.set_points(client, 7, "Ada", 25),
		Db.spawn_unit(client, Db.TeamData.BLUE, at),
		Db.draw(client, 0, Db.ShapeData.of(Db.ShapeData.CIRCLE, circle)),
		Db.draw(client, 0, Db.ShapeData.of(Db.ShapeData.LABEL, "hi")),
		Db.draw(client, 0, Db.ShapeData.of(Db.ShapeData.BLANK)),
	]
	_wait(func(): return requests.all(func(id): return results.has(id)) and _rows("drawing").size() == 3 and _rows("leaders").size() == 1)

	var failures := []
	if Db.TABLES.size() != subscribed:
		failures.append("subscribed to %d of %s" % [subscribed, Db.TABLES])
	for id in requests:
		if id == 0 or not results.has(id) or not results[id][0]:
			failures.append("request %s: %s" % [id, results.get(id)])
	if _rows("player").size() != 1 or _rows("unit").size() != 1 or _rows("board").size() != 1 or _rows("drawing").size() != 3:
		failures.append("rows: %s" % [rows.keys()])
	else:
		var player = _rows("player")[0]
		if player.name != "Ada" or player.level != 3 or player.tags != ["a", "bc"] or player.score != null or player.owner.size() != 32 or player.joined <= 0:
			failures.append("player: %s %s %s %s" % [player.name, player.level, player.tags, player.score])
		var unit = _rows("unit")[0]
		if unit.team != Db.TeamData.BLUE or unit.at.x != 1.5 or unit.path.size() != 1 or unit.path[0].y != -2.0 or unit.target != null:
			failures.append("unit: %s %s %s" % [unit.team, unit.path, unit.target])
		var board = _rows("leaders")[0]
		if board.id != 7 or board.points != 25:
			failures.append("leaders: %s %s" % [board.id, board.points])
		var shapes := {}
		for drawing in _rows("drawing"):
			shapes[drawing.shape.tag] = drawing.shape.value
		if shapes.get(Db.ShapeData.CIRCLE) == null or shapes[Db.ShapeData.CIRCLE].radius != 2.5 or shapes.get(Db.ShapeData.LABEL) != "hi" or not shapes.has(Db.ShapeData.BLANK):
			failures.append("shapes: %s" % shapes)
	# the client keeps the rows: they can be asked for, and a changed one is one UPDATE with what it was
	if Db.get_rows(client, "drawing").size() != 3 or client.row_count("drawing") != 3 or client.row_count("player") != 1:
		failures.append("kept rows: %d drawings, %d players" % [client.row_count("drawing"), client.row_count("player")])
	var kept = Db.find_board(client, 7)
	var seen = Db.find_leaders(client, 7)
	if kept == null or kept.name != "Ada" or kept.points != 25 or seen == null or seen.points != 25 or Db.find_board(client, 8) != null:
		failures.append("find: %s %s" % [kept, seen])
	updates.clear()
	rows.clear()
	var change: int = Db.set_points(client, 7, "Ada", 30)
	_wait(func(): return results.has(change) and updates.size() >= 2)
	var changed := updates.map(func(update): return update[0])
	changed.sort()
	if changed != ["board", "leaders"] or not rows.is_empty():
		failures.append("updates: %s, other rows: %s" % [changed, rows.keys()])
	for update in updates:
		if update[1].points != 25 or update[2].points != 30:
			failures.append("update of %s: %d -> %d" % [update[0], update[1].points, update[2].points])
	if Db.find_board(client, 7).points != 30:
		failures.append("the kept row did not change")
	# the reducer of the schedule and the lifecycle ones are not for clients
	var functions := Db.get_script_method_list().map(func(method): return method.name)
	if not functions.has("create_player") or functions.has("on_tick"):
		failures.append("functions: %s" % [functions])
	client.close()
	if failures.is_empty():
		print("PASS ", rows.keys(), " ", subscribed, " of ", Db.TABLES)
		quit(0)
	else:
		print("FAIL ", failures)
		quit(1)


func _rows(table: String) -> Array:
	return rows.get(table, [])


# Reads events until `done` says so or for 8 s
func _wait(done: Callable) -> void:
	var deadline := Time.get_ticks_msec() + 8000
	while Time.get_ticks_msec() < deadline and not done.call():
		client.poll()
		while client.next_event():
			match client.event_kind():
				2:
					var table := client.event_table()
					if not rows.has(table):
						rows[table] = []
					rows[table].append(Db.decode_row(table, client.event_row_bytes()))
				4:
					subscribed += 1
				9:
					var table := client.event_table()
					updates.append([table, Db.decode_row(table, client.event_old_row_bytes()), Db.decode_row(table, client.event_row_bytes())])
				5:
					results[client.event_request()] = [client.event_ok(), client.event_text()]
				6:
					print("subscription error: ", client.event_text())
		OS.delay_msec(5)
