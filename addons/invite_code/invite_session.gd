class_name InviteSession
extends Node
## Hosts or joins a peer-to-peer ENet game with an invite code, without a
## relay server.
##
## Host:   host(), then show the code that `code_changed` gives.
## Friend: join(code); `joined` or `join_failed` tells how it went.
##
## If no address of the invite answers and both sides have internet IPv6, the
## friend gets an answer code (`answer_needed`) while their game keeps trying.
## The host gives it to let_in(): the host's game then sends single bytes from
## its own port towards the friend, so the host's firewall takes the friend's
## next try for an answer and lets it in.
##
## The node sets `multiplayer.multiplayer_peer`; use RPCs, MultiplayerSpawner
## and the other multiplayer signals as usual.

## Host: the invite code, now and whenever it changes (the router opened the
## port, the network changed). "" when this computer has no usable address.
signal code_changed(code: String)
## Friend: trying address `attempt` of `total`.
signal trying(attempt: int, total: int)
## Friend: nobody answered; give this code to the host. Trying goes on.
signal answer_needed(answer_code: String)
## Friend: in the game.
signal joined
## Friend: no way in (after knock_time, if an answer code was shown).
signal join_failed
## Friend: the connection to the host ended.
signal disconnected

enum State {
	IDLE,
	HOSTING,
	TRYING,   ## friend: waiting for an address to answer
	WAITING,  ## friend: a pause before all addresses are tried again
	JOINED,
}

## A friend's game sends from the same port every try (the host's port + 1, or
## the next free one), so an answer code stays good. After a broken connection
## it takes the next of CLIENT_PORTS; let_in() knocks towards all of them.
const CLIENT_PORTS := 4
const CLIENT_PORT_TRIES := 16
const KNOCK_EVERY := 0.4
## One byte: too short for ENet, which ignores it.
const KNOCK := [0x2a]
const RETRY_PAUSE := 1.0
const CODE_CHECK_EVERY := 2.0

## The UDP port to host on; also the default for a plain address in join().
@export_range(1024, 65535) var port: int = 24575
## Friends who can be connected at once, not counting the host.
@export_range(1, 4095) var max_clients: int = 8
## Host: ask the router to open the port (UPnP).
@export var use_upnp: bool = true
## The name the router shows for the opened port.
@export var upnp_description: String = "Godot game"
## Friend: seconds each address gets to answer.
@export var attempt_time: float = 4.0
## Friend: seconds to keep trying after the answer code was shown.
@export var knock_time: float = 180.0
## Host: seconds let_in() keeps knocking.
@export var let_in_time: float = 120.0

var state: State = State.IDLE
## Host: the current invite code.
var code: String = ""
## Friend: the answer code shown ("": none).
var answer_code: String = ""
## Friend: the port this game sends from (0 until the first try).
var client_port: int = 0
## Tests: show an answer code whatever the addresses are (loopback).
var force_answer: bool = false

var _opener: PortOpener
var _code_check_in: float = 0.0
var _addresses: PackedStringArray = PackedStringArray()
var _join_port: int = 0
var _attempt: int = -1
var _attempt_left: float = 0.0
## Which try a late "connection failed" belongs to.
var _try_id: int = 0
var _retry_in: float = 0.0
var _knock_left: float = 0.0
var _port_base: int = 0
var _rotate_port: bool = false
## Host: [address, port] pairs to knock towards.
var _let_in: Array = []
var _let_in_left: float = 0.0
var _knock_in: float = 0.0


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	NetAddresses.start()
	_opener = PortOpener.new()
	_opener.name = "PortOpener"
	add_child(_opener)
	_opener.changed.connect(_refresh_code)
	multiplayer.connected_to_server.connect(_on_connected)
	multiplayer.connection_failed.connect(_on_connection_failed)
	multiplayer.server_disconnected.connect(_on_server_disconnected)


func _exit_tree() -> void:
	leave()
	NetAddresses.finish()


func _process(delta: float) -> void:
	match state:
		State.HOSTING:
			_code_check_in -= delta
			if _code_check_in <= 0.0:
				_refresh_code()
			_tick_let_in(delta)
		State.TRYING:
			_knock_left -= delta
			_attempt_left -= delta
			if _attempt_left <= 0.0:
				_attempt_failed(_try_id)
		State.WAITING:
			_knock_left -= delta
			_retry_in -= delta
			if _retry_in <= 0.0:
				_attempt = -1
				if not _try_next():
					_round_over()


# --- Host ----------------------------------------------------------------------

## Starts hosting. The code is in `code` right away; it changes when the
## router opens the port.
func host() -> Error:
	leave()
	var peer := ENetMultiplayerPeer.new()
	var err := peer.create_server(port, max_clients)
	if err != OK:
		return err
	multiplayer.multiplayer_peer = peer
	state = State.HOSTING
	NetAddresses.start(true)  # The temporary IPv6 address changes daily.
	_refresh_code()
	if use_upnp:
		_opener.description = upnp_description
		_opener.start(port)
	return OK


## Lets in a friend whose game showed an answer code. ERR_INVALID_DATA: not a
## code; ERR_INVALID_PARAMETER: an invite code, not an answer; ERR_UNCONFIGURED:
## not hosting.
func let_in(friend_code: String) -> Error:
	if state != State.HOSTING:
		return ERR_UNCONFIGURED
	var found := InviteCode.find_answer(friend_code)
	var d := InviteCode.decode(found if found != "" else friend_code)
	if d.is_empty():
		return ERR_INVALID_DATA
	if not d["answer"]:
		return ERR_INVALID_PARAMETER
	for a in d["addresses"] as PackedStringArray:
		for k in CLIENT_PORTS:
			var target := [a, int(d["port"]) + k]
			if target[1] <= 65535 and not _let_in.has(target):
				_let_in.append(target)
	_let_in_left = let_in_time
	_knock_in = 0.0
	return OK


## Host: seconds of knocking left (0: not letting anyone in).
func letting_in() -> float:
	return _let_in_left


## Host: what the router said about opening the port.
func router_state() -> PortOpener.State:
	return _opener.state


func _refresh_code() -> void:
	if state != State.HOSTING:
		return
	_code_check_in = CODE_CHECK_EVERY
	var external := _opener.external if _opener.state == PortOpener.State.OPEN else ""
	var now := InviteCode.encode(InviteCode.candidates(external, IP.get_local_addresses(), NetAddresses.ipv6()), port)
	if now != code:
		code = now
		code_changed.emit(code)


func _tick_let_in(delta: float) -> void:
	if _let_in_left <= 0.0:
		return
	_let_in_left = maxf(_let_in_left - delta, 0.0)
	if _let_in_left == 0.0:
		_let_in.clear()
		return
	_knock_in -= delta
	if _knock_in > 0.0:
		return
	_knock_in = KNOCK_EVERY
	var peer := multiplayer.multiplayer_peer as ENetMultiplayerPeer
	if peer == null or peer.host == null:
		return
	for t: Array in _let_in:
		peer.host.socket_send(t[0], t[1], PackedByteArray(KNOCK))


# --- Friend ----------------------------------------------------------------------

## Joins with an invite code or a plain address. ERR_INVALID_DATA: neither;
## ERR_INVALID_PARAMETER: an answer code, which goes to the host's let_in();
## ERR_CANT_CONNECT: no address could even be tried. Looking up a host name
## blocks for a moment; codes and IP addresses do not.
func join(text: String) -> Error:
	var target := InviteCode.parse(text, port)
	if target.is_empty():
		return ERR_INVALID_DATA
	if target["answer"]:
		return ERR_INVALID_PARAMETER
	leave()
	_addresses = target["addresses"]
	_join_port = int(target["port"])
	_attempt = -1
	if not _try_next():
		leave()
		return ERR_CANT_CONNECT
	return OK


func _try_next() -> bool:
	_close_peer()
	_try_id += 1
	while _attempt + 1 < _addresses.size():
		_attempt += 1
		var peer := ENetMultiplayerPeer.new()
		if _create_client(peer, _addresses[_attempt]) == OK:
			multiplayer.multiplayer_peer = peer
			state = State.TRYING
			_attempt_left = attempt_time
			trying.emit(_attempt + 1, _addresses.size())
			return true
	return false


## The connection, from client_port (the same every try); if that port is
## taken (another copy of the game on this computer), the next free one.
func _create_client(peer: ENetMultiplayerPeer, address: String) -> Error:
	if _rotate_port and client_port != 0:
		client_port = _port_base + (client_port - _port_base + 1) % CLIENT_PORTS
	_rotate_port = false
	var ip := address
	if not address.is_valid_ip_address():
		ip = IP.resolve_hostname(address)
		if ip == "":
			return ERR_CANT_RESOLVE
	# Over internet IPv6, from the lasting address: it is in the answer code.
	# Not towards this same computer: it would answer from another address.
	var source := ""
	if InviteCode.is_global_v6(ip) and not IP.get_local_addresses().has(ip):
		source = NetAddresses.lasting()
	var first := client_port if client_port != 0 else _join_port + 1
	var err := ERR_CANT_CREATE
	for i in CLIENT_PORT_TRIES:
		var local := first + i
		if local > 65535:
			local -= CLIENT_PORT_TRIES * 2  # Next to the last port: from below.
		if local == _join_port:
			continue
		err = ERR_CANT_CREATE
		if source != "":
			peer.set_bind_ip(source)
			err = peer.create_client(ip, _join_port, 0, 0, 0, local)
			if err != OK:
				peer.set_bind_ip("*")  # That address is gone: any.
		if err != OK:
			err = peer.create_client(ip, _join_port, 0, 0, 0, local)
		if err == OK:
			client_port = local
			if _port_base == 0:
				_port_base = local
			return OK
		if err != ERR_CANT_CREATE:
			return err  # The address, not the port.
	return err


func _attempt_failed(id: int) -> void:
	if state != State.TRYING or id != _try_id:
		return
	if not _try_next():
		_round_over()


## Every address was tried: again after a pause while knocking, or give up.
func _round_over() -> void:
	if answer_code == "" and _can_knock():
		answer_code = InviteCode.encode(NetAddresses.ipv6(), client_port, true)
		if answer_code != "":
			_knock_left = knock_time
			state = State.WAITING
			_retry_in = RETRY_PAUSE
			answer_needed.emit(answer_code)
			return
	if answer_code != "" and _knock_left > 0.0:
		state = State.WAITING
		_retry_in = RETRY_PAUSE
		return
	leave()
	join_failed.emit()


## Knocking works where both sides have internet IPv6: no address translation
## in the way, only firewalls.
func _can_knock() -> bool:
	if client_port == 0 or NetAddresses.ipv6().is_empty():
		return false
	if force_answer:
		return true
	for a in _addresses:
		if InviteCode.is_global_v6(a):
			return true
	return false


func _on_connected() -> void:
	if state == State.TRYING:
		state = State.JOINED
		answer_code = ""
		joined.emit()


func _on_connection_failed() -> void:
	_attempt_failed.call_deferred(_try_id)


func _on_server_disconnected() -> void:
	if state == State.JOINED:
		_lost.call_deferred(_try_id)


func _lost(id: int) -> void:
	if state != State.JOINED or id != _try_id:
		return
	# The host may still send to the old port for a moment.
	_rotate_port = true
	leave()
	disconnected.emit()


# --- Both --------------------------------------------------------------------------

## Stops hosting, joining or playing, and closes the router's port.
func leave() -> void:
	if state == State.IDLE:
		return
	state = State.IDLE
	_try_id += 1
	_opener.stop()
	_close_peer()
	code = ""
	answer_code = ""
	_let_in.clear()
	_let_in_left = 0.0


func _close_peer() -> void:
	var peer := multiplayer.multiplayer_peer as ENetMultiplayerPeer
	if peer:
		peer.close()
	multiplayer.multiplayer_peer = OfflineMultiplayerPeer.new()
