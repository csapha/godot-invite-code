extends Node
## godot --headless --path . res://tests/tests.tscn
## Everything runs on this computer's loopback; no router is asked.
## Only some parts (they can run side by side): add "-- codes router".

const PORT := 24801

var _passed := 0
var _failed := 0


func _ready() -> void:
	var parts := {
		"codes": func() -> void:
			_codes()
			_typing()
			_addresses(),
		"router": _opener, "join": _join_by_code, "answer": _answer_code, "knocks": _knocks, "demo": _demo,
	}
	var wanted := OS.get_cmdline_user_args()
	for part in wanted:
		_check(parts.has(part), "there is a part called %s" % part)
	for part: String in parts:
		if wanted.is_empty() or part in wanted:
			await parts[part].call()
	print("%d passed, %d failed" % [_passed, _failed])
	get_tree().quit(1 if _failed > 0 else 0)


func _check(ok: bool, what: String) -> void:
	if ok:
		_passed += 1
	else:
		_failed += 1
	print("%s  %s" % ["PASS" if ok else "FAIL", what])


func _until(done: Callable, seconds: float) -> bool:
	var end := Time.get_ticks_msec() + int(seconds * 1000.0)
	while Time.get_ticks_msec() < end:
		if done.call():
			return true
		await get_tree().process_frame
	return done.call()


# --- Codes -----------------------------------------------------------------------

func _codes() -> void:
	var one := InviteCode.encode(PackedStringArray(["203.0.113.7"]), 24575)
	_check(one.length() == 17 and one.count("-") == 2, "one IPv4 address: 15 characters in 3 groups")
	var d := InviteCode.decode(one)
	_check(d.get("addresses") == PackedStringArray(["203.0.113.7"]) and d.get("port") == 24575
		and d.get("answer") == false, "and back")
	var mixed := PackedStringArray(["203.0.113.7", "2001:db8::1", "::1", "2001:db8:0:1::", "10.0.0.4"])
	d = InviteCode.decode(InviteCode.encode(mixed, 65535))
	_check(d.get("addresses") == mixed and d.get("port") == 65535, "IPv4 and IPv6 together keep their order")
	_check(InviteCode.encode(PackedStringArray(["no"]), 24575) == ""
		and InviteCode.encode(PackedStringArray(["::ffff:1.2.3.4"]), 24575) == ""
		and InviteCode.encode(mixed, 80) == "", "no code without a usable address or port")
	var many := PackedStringArray()
	for i in 9:
		many.append("10.0.0.%d" % (i + 1))
	_check(InviteCode.decode(InviteCode.encode(many, 24575))["addresses"].size() == InviteCode.MAX_ADDRESSES,
		"at most MAX_ADDRESSES go in")
	var answer := InviteCode.encode(PackedStringArray(["2001:db8::7"]), 24576, true)
	_check(InviteCode.decode(answer).get("answer", false), "an answer code knows it is one")
	_check(InviteCode.find_answer("here you go: %s\nthanks!" % answer) == answer
		and InviteCode.find_answer(one) == "" and InviteCode.find_answer("see you at 8") == "",
		"an answer code is found inside a message, an invite is not taken for one")


func _typing() -> void:
	var one := InviteCode.encode(PackedStringArray(["203.0.113.7"]), 24575)
	var good := InviteCode.decode(one)
	var slip := one.to_lower().replace("-", " ").replace("0", "o").replace("1", "l")
	_check(InviteCode.decode(slip) == good, "lower case, spaces, O for 0, L for 1")
	var plain := one.replace("-", "")
	# The last character holds spare bits: a slip there may change nothing.
	var misled := 0
	for i in plain.length():
		for c in InviteCode.ALPHABET:
			var d := InviteCode.decode(plain.substr(0, i) + c + plain.substr(i + 1))
			if not d.is_empty() and d != good:
				misled += 1
	_check(misled == 0, "one wrong character never leads to another address")
	_check(InviteCode.decode(one.substr(0, 10)).is_empty() and InviteCode.decode(one + "Q").is_empty(),
		"too short and too long are refused")
	var typed := {
		"1.2.3.4": ["1.2.3.4", 5000], "1.2.3.4:24575": ["1.2.3.4", 24575],
		"[2001:db8::1]:24575": ["2001:db8::1", 24575], "2001:db8::1": ["2001:db8::1", 5000],
		"my-pc.local:2000": ["my-pc.local", 2000],
	}
	var parsed := true
	for text: String in typed:
		var p := InviteCode.parse(text, 5000)
		parsed = parsed and not p.is_empty() and p["addresses"][0] == typed[text][0] and p["port"] == typed[text][1]
	_check(parsed, "plain addresses and names, with or without a port")
	var refused := true
	for text: String in ["", "not an address", "1.2.3.4:99999", "1.2.3.4:80", "[::1", "1.2.3.4:x"]:
		refused = refused and InviteCode.parse(text, 5000).is_empty()
	_check(refused, "anything else is refused")


func _addresses() -> void:
	var local := PackedStringArray(["127.0.0.1", "::1", "169.254.10.10", "192.168.100.8", "fe80::1",
		"2001:db8::5", "2001:db8::99", "100.100.1.2", "10.0.0.4"])
	_check(InviteCode.candidates("203.0.113.7", local) == PackedStringArray(["203.0.113.7", "100.100.1.2",
		"2001:db8::5", "2001:db8::99", "10.0.0.4", "192.168.100.8"]),
		"the order: internet, VPN, IPv6, home network; loopback and link-local stay out")
	_check(InviteCode.candidates("100.70.1.1", PackedStringArray(["10.0.0.4"])) == PackedStringArray(["10.0.0.4"]),
		"a shared (CGNAT) router address stays out")
	var found := PackedStringArray(["2001:db8::a1", "2001:db8::a2", "2001:db8::a3", "2001:db8::5"])
	var picked := NetAddresses.pick(found, found)
	_check(picked.size() == NetAddresses.MAX and picked[-1] == "2001:db8::5", "the lasting IPv6 address always goes in")


# --- The router --------------------------------------------------------------------

func _opener() -> void:
	var o := PortOpener.new()
	add_child(o)
	o.prober = func(_p: int) -> Dictionary: return {"state": PortOpener.State.OPEN, "external": "203.0.113.7"}
	o.start(PORT)
	_check(o.state == PortOpener.State.WORKING, "asking the router")
	await get_tree().process_frame
	_check(o.state == PortOpener.State.OPEN and o.external == "203.0.113.7", "the port is open")
	o.stop()
	_check(o.state == PortOpener.State.OFF and o.external == "", "stop() closes it")
	o.start(PORT)
	o.stop()
	await get_tree().process_frame
	await get_tree().process_frame
	_check(o.state == PortOpener.State.OFF, "an answer after stop() is dropped")
	# The real search, on loopback only: nothing there, no router is touched.
	o.prober = Callable()
	o.multicast_if = "127.0.0.1"
	o.start(PORT)
	_check(await _until(func() -> bool: return o.state == PortOpener.State.NO_ROUTER, 15.0), "no router: said so")
	o.queue_free()


# --- Sessions ----------------------------------------------------------------------

## A session with its own multiplayer API, so two can run in one process.
func _session(title: String, port: int) -> InviteSession:
	var root := Node.new()
	root.name = title
	add_child(root)
	get_tree().set_multiplayer(MultiplayerAPI.create_default_interface(), root.get_path())
	var s := InviteSession.new()
	s.port = port
	s.use_upnp = false
	s.attempt_time = 0.7
	root.add_child(s)
	return s


func _end(s: InviteSession) -> void:
	var root: Node = s
	while root.get_parent() != self:
		root = root.get_parent()
	var path := root.get_path()
	root.free()
	get_tree().set_multiplayer(null, path)


func _loopback_code(port: int) -> String:
	return InviteCode.encode(PackedStringArray(["127.0.0.1"]), port)


func _join_by_code() -> void:
	var host := _session("HostA", PORT)
	var friend := _session("FriendA", PORT)
	var codes: Array = []
	host.code_changed.connect(func(c: String) -> void: codes.append(c))
	_check(host.host() == OK and host.state == InviteSession.State.HOSTING, "hosting")
	_check(codes.is_empty() or InviteCode.decode(codes[0]).get("port") == PORT, "the code has the host's port")
	_check(friend.join("nonsense!") == ERR_INVALID_DATA and friend.state == InviteSession.State.IDLE,
		"join() refuses what is not a code")
	_check(friend.join(InviteCode.encode(PackedStringArray(["2001:db8::7"]), PORT, true)) == ERR_INVALID_PARAMETER,
		"join() refuses an answer code")
	# Nobody answers on 192.0.2.1 (an address for documentation).
	var tries: Array = []
	friend.trying.connect(func(a: int, n: int) -> void: tries.append([a, n]))
	var two := InviteCode.encode(PackedStringArray(["192.0.2.1", "127.0.0.1"]), PORT)
	_check(friend.join(two) == OK, "join() takes the code")
	_check(await _until(func() -> bool: return friend.state == InviteSession.State.JOINED, 6.0), "the friend is in")
	_check(tries == [[1, 2], [2, 2]], "a dead address first, then the good one %s" % [tries])
	_check(await _until(func() -> bool: return host.multiplayer.get_peers().size() == 1, 2.0), "the host sees them")
	var first_port := friend.client_port
	var lost: Array = []
	friend.disconnected.connect(func() -> void: lost.append(true))
	host.leave()
	_check(await _until(func() -> bool: return lost.size() == 1, 6.0) and friend.state == InviteSession.State.IDLE,
		"the host leaves: the friend is told once")
	_check(host.host() == OK and friend.join(_loopback_code(PORT)) == OK, "hosting and joining again")
	_check(await _until(func() -> bool: return friend.state == InviteSession.State.JOINED, 6.0)
		and friend.client_port == first_port + 1, "back in, from the next port")
	friend.leave()
	_check(await _until(func() -> bool: return host.multiplayer.get_peers().is_empty(), 6.0), "the friend leaves")
	var failed: Array = []
	friend.join_failed.connect(func() -> void: failed.append(true))
	host.leave()
	NetAddresses.use_stand_in = true  # No IPv6 here: no answer code.
	friend.join(_loopback_code(PORT))
	_check(await _until(func() -> bool: return failed.size() == 1, 6.0) and friend.state == InviteSession.State.IDLE,
		"nobody hosts: join_failed")
	NetAddresses.use_stand_in = false
	_end(friend)
	_end(host)


func _answer_code() -> void:
	NetAddresses.use_stand_in = true
	NetAddresses.stand_in = PackedStringArray(["127.0.0.1"])
	var host := _session("HostB", PORT + 20)
	var friend := _session("FriendB", PORT + 20)
	friend.force_answer = true
	var answers: Array = []
	friend.answer_needed.connect(func(a: String) -> void: answers.append(a))
	friend.join(_loopback_code(PORT + 20))
	_check(await _until(func() -> bool: return answers.size() == 1, 6.0), "nobody answers: an answer code")
	var d := InviteCode.decode(answers[0] if answers.size() > 0 else "")
	_check(d.get("answer", false) and d.get("port") == friend.client_port, "with the port the friend sends from")
	host.host()
	_check(host.let_in(_loopback_code(PORT + 20)) == ERR_INVALID_PARAMETER and host.let_in("junk") == ERR_INVALID_DATA,
		"let_in() refuses an invite code and junk")
	_check(host.let_in("paste this: " + str(answers[0])) == OK and host.letting_in() > 0.0, "let_in() takes the answer")
	_check(await _until(func() -> bool: return friend.state == InviteSession.State.JOINED, 8.0),
		"the friend, still trying, gets in while being knocked at")
	_check(answers.size() == 1 and friend.answer_code == "", "the answer code was shown once")
	friend.leave()
	# Giving up.
	host.leave()
	friend.knock_time = 1.5
	var failed: Array = []
	friend.join_failed.connect(func() -> void: failed.append(true))
	friend.join(_loopback_code(PORT + 20))
	_check(await _until(func() -> bool: return failed.size() == 1, 10.0) and answers.size() == 2,
		"nobody lets them in: join_failed after knock_time")
	_end(friend)
	_end(host)
	NetAddresses.use_stand_in = false
	NetAddresses.stand_in = PackedStringArray()


func _knocks() -> void:
	var ear := PacketPeerUDP.new()
	ear.bind(PORT + 41, "127.0.0.1")
	var host := _session("HostC", PORT + 40)
	_check(host.let_in("junk") == ERR_UNCONFIGURED, "let_in() needs a hosted game")
	host.host()
	host.let_in(InviteCode.encode(PackedStringArray(["127.0.0.1"]), PORT + 41, true))
	_check(await _until(func() -> bool: return ear.get_available_packet_count() >= 2, 4.0), "knocks go out")
	var packet := ear.get_packet()
	_check(packet.size() == 1 and ear.get_packet_port() == PORT + 40, "one byte each, from the game's own port")
	host.let_in_time = 0.3
	host.let_in(InviteCode.encode(PackedStringArray(["127.0.0.1"]), PORT + 41, true))
	_check(await _until(func() -> bool: return host.letting_in() == 0.0, 3.0), "and stop after let_in_time")
	ear.close()
	_end(host)


func _demo() -> void:
	NetAddresses.use_stand_in = true
	var demos: Array = []
	for title: String in ["HostD", "FriendD"]:
		var root := Node.new()
		root.name = title
		add_child(root)
		get_tree().set_multiplayer(MultiplayerAPI.create_default_interface(), root.get_path())
		var demo: Node = load("res://demo/demo.tscn").instantiate()
		demo.get_node("InviteSession").use_upnp = false
		demo.get_node("InviteSession").port = PORT + 60
		root.add_child(demo)
		demos.append(demo)
	var host: Node = demos[0]
	var friend: Node = demos[1]
	host._on_let_in()
	_check(host.status.text == "Host a game first.", "demo: Let In before hosting says what to do")
	host._on_host()
	friend.join_box.text = _loopback_code(PORT + 60)
	friend._on_join()
	_check(await _until(func() -> bool: return friend.status.text == "Joined.", 6.0), "demo: the friend joins")
	friend._on_send("hello")
	_check(await _until(func() -> bool: return "hello" in host.chat_log.get_parsed_text(), 3.0), "demo: and is heard")
	host._on_send("hi there")
	_check(await _until(func() -> bool: return "1: hi there" in friend.chat_log.get_parsed_text(), 3.0), "demo: both ways")
	host._on_leave()
	_check(await _until(func() -> bool: return "ended" in friend.status.text, 6.0), "demo: the host leaves")
	_end(friend.session)
	_end(host.session)
	NetAddresses.use_stand_in = false
