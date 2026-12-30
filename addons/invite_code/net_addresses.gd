class_name NetAddresses
extends RefCounted
## This computer's internet IPv6 addresses, in the order it sends from them.
##
## Why it matters: a computer usually has two (or more) internet IPv6
## addresses: a lasting one and a "temporary" one that changes every day.
## Windows sends from the temporary one. A game's socket listens on all of
## them, but it answers from the one Windows picks: a friend who knocks on the
## lasting one gets the answer from the other, and their game drops it (it
## came from the wrong address). So an invite lists the addresses that are in
## use, the temporary one first, and the friend's game tries them in turn.
##
## On Windows the list comes from Get-NetIPAddress (only addresses in the
## "Preferred" state, sorted by how long they stay preferred: the temporary
## one runs out first). That takes about a second, so it runs on a thread
## (start()). Elsewhere, or until it is done: the global addresses
## IP.get_local_addresses() gives.

const MAX := 3

## Tests: replaces the lookup (a list of addresses, in order).
static var stand_in: PackedStringArray = PackedStringArray()
static var use_stand_in: bool = false
## Tests: lasting() with the stand-in ("": none).
static var lasting_stand_in: String = ""

static var _found: PackedStringArray = PackedStringArray()
static var _done: bool = false
static var _thread: Thread


## Starts the lookup (once; again with `again`, e.g. when hosting a new game
## hours later and the temporary address may have changed).
static func start(again: bool = false) -> void:
	if not OS.has_feature("windows"):
		return
	if _thread != null:
		if _thread.is_alive():
			return
		_thread.wait_to_finish()
		_thread = null
		if not again:
			return
	_thread = Thread.new()
	_thread.start(_look_up)


## The global IPv6 addresses to send to a friend, in the order to try (at
## most MAX); empty when this computer has none.
static func ipv6() -> PackedStringArray:
	if use_stand_in:
		return stand_in
	if _thread != null and not _thread.is_alive():
		_thread.wait_to_finish()
		_thread = null
	var local := PackedStringArray()
	for a in IP.get_local_addresses():
		if InviteCode.is_global_v6(a.get_slice("%", 0)) and not local.has(a):
			local.append(a)
	if _done:
		var out := pick(_found, local)
		if not out.is_empty():
			return out
	return local.slice(0, MAX)


## Of the addresses found (in the order to send from), those still on the
## computer (`local`: it may have moved to another network), at most MAX; the
## lasting one (the last) always goes in: a friend's game sends from it
## (lasting()), and InviteSession.let_in() knocks towards these.
static func pick(found: PackedStringArray, local: PackedStringArray) -> PackedStringArray:
	var out := PackedStringArray()
	for a in found:
		if local.has(a):
			out.append(a)
	if out.size() > MAX:
		out = out.slice(0, MAX - 1) + out.slice(out.size() - 1)
	return out


## The address that stays longest (the computer's lasting IPv6 address, not
## the temporary one that changes every day), or "" when not known (not
## Windows, the lookup not done yet). InviteSession joins from it, so the
## host can knock towards an address that is in the answer code.
static func lasting() -> String:
	if use_stand_in:
		return lasting_stand_in
	if not _done:
		return ""
	var list := ipv6()
	for i in range(_found.size() - 1, -1, -1):
		if list.has(_found[i]):
			return _found[i]
	return ""


## Waits for the lookup (the game is closing, or a test needs it now).
static func finish() -> void:
	if _thread != null:
		_thread.wait_to_finish()
		_thread = null


# --- On the thread -------------------------------------------------------------

static func _look_up() -> void:
	var out: Array = []
	var cmd := "Get-NetIPAddress -AddressFamily IPv6 -AddressState Preferred -ErrorAction SilentlyContinue | " \
		+ "Where-Object { -not $_.SkipAsSource } | " \
		+ "ForEach-Object { '{0} {1}' -f $_.IPAddress, [int64]$_.PreferredLifetime.TotalSeconds }"
	var code := OS.execute("powershell.exe", ["-NoProfile", "-NonInteractive", "-Command", cmd], out)
	var rows: Array = []
	if code == 0 and not out.is_empty():
		for line in String(out[0]).split("\n"):
			var parts := line.strip_edges().split(" ")
			if parts.size() == 2 and InviteCode.is_global_v6(parts[0]):
				rows.append([parts[0], parts[1].to_int()])
	# The temporary address (it stays preferred for a day at most) first:
	# Windows sends from it.
	rows.sort_custom(func(a: Array, b: Array) -> bool: return int(a[1]) < int(b[1]))
	var found := PackedStringArray()
	for r: Array in rows:
		if not found.has(r[0]):
			found.append(r[0])
	_found = found
	_done = true
