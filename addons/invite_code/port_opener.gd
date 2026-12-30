class_name PortOpener
extends Node
## While hosting: asks the router to open a UDP port (UPnP) and reads the
## address the internet sees, for the invite code. The router is asked on a
## thread (finding it can take seconds). The port is opened for LEASE seconds
## and asked again before that runs out; stop() closes it again, and so does
## leaving the scene tree.

signal changed

enum State {
	OFF,        ## not started
	WORKING,    ## asking the router
	OPEN,       ## the port is open: friends anywhere can join
	NO_ROUTER,  ## no router answered (UPnP off or not there)
	REFUSED,    ## the router answered but did not open the port
	SHARED,     ## the router's own address is not on the internet (CGNAT, two routers)
}

## Seconds the router keeps the port open, and when to ask again.
const LEASE := 7200
const RENEW_AFTER := 3000.0
const DISCOVER_MS := 2000

## The name the router shows for the opened port.
var description: String = "Godot game"
var state: State = State.OFF
## The internet address the router reports (State.OPEN).
var external: String = ""
var port: int = 0
## Tests: replaces the router talk; func(port: int) -> {state: State, external: String}.
var prober: Callable
## Tests: look for the router on this interface only ("127.0.0.1": none is
## found, the router is never touched).
var multicast_if: String = ""

var _thread: Thread
var _upnp: UPNP
## The router talk of the thread running now (made and freed on the main thread).
var _asking: UPNP
var _lease: int = LEASE
var _renew_left: float = 0.0
## Which start() an answer belongs to: an answer for an earlier one (the
## session ended while the router was asked) closes its port again.
var _generation: int = 0
## Set by stop() while the thread still asks: close the port as soon as it opens.
var _cancelled: bool = false


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS


func start(p: int) -> void:
	stop()
	if _thread:
		# An earlier session's router talk: let it finish (its answer closes
		# its own port).
		_thread.wait_to_finish()
		_thread = null
	_generation += 1
	_cancelled = false
	port = p
	_set_state(State.WORKING)
	if prober.is_valid():
		var r: Dictionary = prober.call(p)
		r["generation"] = _generation
		_finish.call_deferred(r)
		return
	_asking = UPNP.new()
	if multicast_if != "":
		_asking.discover_multicast_if = multicast_if
	_thread = Thread.new()
	_thread.start(_ask_router.bind(_asking, p, _generation))


## Closes the port (if it was opened) and forgets the address.
func stop() -> void:
	_generation += 1
	if _thread and _thread.is_alive():
		_cancelled = true  # The thread closes it if it gets that far.
	elif _thread:
		_thread.wait_to_finish()
		_thread = null
	if _upnp and state == State.OPEN:
		_upnp.delete_port_mapping(port, "UDP")
	_upnp = null
	external = ""
	if state != State.OFF:
		_set_state(State.OFF)


## Leaving the tree: wait for the router talk and close the port.
func shut_down() -> void:
	_cancelled = true
	if _thread:
		_thread.wait_to_finish()
		_thread = null
	stop()


func _exit_tree() -> void:
	shut_down()


func _process(delta: float) -> void:
	if state != State.OPEN or _lease == 0 or _upnp == null or (_thread and _thread.is_alive()):
		return
	_renew_left -= delta
	if _renew_left <= 0.0:
		_renew_left = RENEW_AFTER
		if _thread:
			_thread.wait_to_finish()
		_thread = Thread.new()
		_thread.start(_renew.bind(_upnp, port, _lease))


# --- On the thread -----------------------------------------------------------------

func _ask_router(u: UPNP, p: int, generation: int) -> void:
	var result := {"state": State.NO_ROUTER, "external": "", "upnp": null, "lease": LEASE,
		"port": p, "generation": generation}
	if u.discover(DISCOVER_MS, 2, "InternetGatewayDevice") == UPNP.UPNP_RESULT_SUCCESS \
			and u.get_device_count() > 0 and u.get_gateway() and u.get_gateway().is_valid_gateway():
		var ext := u.query_external_address()
		if ext != "" and not InviteCode.is_public_v4(ext):
			result["state"] = State.SHARED
		else:
			var r := u.add_port_mapping(p, p, description, "UDP", LEASE)
			if r == UPNP.UPNP_RESULT_ONLY_PERMANENT_LEASE_SUPPORTED:
				result["lease"] = 0
				r = u.add_port_mapping(p, p, description, "UDP", 0)
			if r == UPNP.UPNP_RESULT_SUCCESS:
				result["state"] = State.OPEN
				result["external"] = ext
				result["upnp"] = u
				if _cancelled:
					u.delete_port_mapping(p, "UDP")
			else:
				result["state"] = State.REFUSED
	_finish.call_deferred(result)


func _renew(u: UPNP, p: int, lease: int) -> void:
	u.add_port_mapping(p, p, description, "UDP", lease)


# --- Back on the main thread ---------------------------------------------------------

func _finish(result: Dictionary) -> void:
	if _thread and not _thread.is_alive():
		_thread.wait_to_finish()
		_thread = null
		_asking = null
	if int(result.get("generation", -1)) != _generation:
		# The session it was for has ended: close what it opened.
		var old: UPNP = result.get("upnp")
		if old and int(result.get("state", 0)) == State.OPEN:
			old.delete_port_mapping(int(result.get("port", port)), "UDP")
		return
	_cancelled = false
	_upnp = result.get("upnp")
	_lease = int(result.get("lease", LEASE))
	_renew_left = RENEW_AFTER
	external = String(result.get("external", ""))
	_set_state(int(result.get("state", State.NO_ROUTER)) as State)


func _set_state(s: State) -> void:
	state = s
	changed.emit()
