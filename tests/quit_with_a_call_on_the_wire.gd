extends SceneTree

## Run by test_http_client.gd as a process of its own: quits with one call on the wire and
## one waiting for a slot. A game quitting must be told nothing, as its nodes are going.


func _initialize() -> void:
	var silent := TCPServer.new()
	silent.listen(0, "127.0.0.1")
	var client := FlockHttpClient.new()
	client.max_concurrent_requests = 1
	client.configure("http://127.0.0.1:%d" % [silent.get_local_port()], "key-123")
	root.add_child(client)
	await process_frame
	for i in 2:
		client.send("get_game").completed.connect(func(result: FlockResult) -> void:
			print("TOLD THE GAME " + result.error_code()))
	print("ON THE WIRE %d" % [client.in_flight_count()])
	await process_frame
	quit()
