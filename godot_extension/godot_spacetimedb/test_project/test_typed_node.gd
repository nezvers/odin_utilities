extends SceneTree

# Run after test_typed.gd, against the same database `rich` and its generated_db.gd: the Node flavour with cached tables tells a changed row by the signal `row_updated`, with what it was.

var client: SpacetimeDBClientNode
var Db: GDScript
var call_sent := false
var old_points := -1
var new_points := -1
var started := 0


func _initialize() -> void:
	var port := int(OS.get_cmdline_user_args()[0])
	Db = load("res://generated_db.gd")
	client = SpacetimeDBClientNode.new()
	root.add_child(client)
	Db.cache_all(client)
	client.row_updated.connect(func(table: String, before: PackedByteArray, after: PackedByteArray) -> void:
		if table == "board":
			old_points = Db.decode_row(table, before).points
			new_points = Db.decode_row(table, after).points)
	client.subscribed.connect(func(_request: int) -> void:
		var board = Db.find_board(client, 7)
		if board != null and not call_sent:
			call_sent = true
			Db.set_points(client, board.id, board.name, board.points + 5))
	if not client.open("127.0.0.1", port, "rich", ""):
		print("FAIL open: ", client.error())
		quit(1)
		return
	client.subscribe("SELECT * FROM board")
	started = Time.get_ticks_msec()


func _process(_delta: float) -> bool:
	if new_points >= 0:
		var kept = Db.find_board(client, 7)
		client.close()
		if new_points == old_points + 5 and kept != null and kept.points == new_points:
			print("PASS ", old_points, " -> ", new_points)
			quit(0)
		else:
			print("FAIL ", old_points, " -> ", new_points)
			quit(1)
		return true
	if Time.get_ticks_msec() - started > 8000:
		print("FAIL no update: called ", call_sent, ", rows ", client.row_count("board"))
		quit(1)
		return true
	return false
