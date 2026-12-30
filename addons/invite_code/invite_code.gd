class_name InviteCode
extends RefCounted
## Packs a host's addresses and port into one short code that a player can
## copy to a friend, and reads it back.
##
## Format: version and count, which addresses are IPv6, the port, the
## addresses, a CRC-8; written in Crockford's base32 (no I, L, O, U) in groups
## of five, so it reads aloud and survives lower case, spaces, O for 0 and
## I or L for 1. One IPv4 address: 15 characters, "XXXXX-XXXXX-XXXXX".
## parse() also takes a plain address: "1.2.3.4", "1.2.3.4:24575",
## "[2001:db8::1]:24575", "2001:db8::1", a host name.
##
## An answer code is the same thing the other way round (another version
## number): the friend's IPv6 addresses and the port their game knocks from,
## for when the host's router does not let them in (InviteSession.let_in()).
##
## A code is not encrypted: anyone who has it can read the addresses in it.

const VERSION := 1
const ANSWER_VERSION := 2
const MAX_ADDRESSES := 6
## IPv6 addresses in an invite: a computer usually has a lasting one and a
## temporary one, and answers from the temporary one (NetAddresses).
const V6_IN_INVITE := 2
const ALPHABET := "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
const GROUP := 5
const MIN_PORT := 1024
## find_answer() looks only at text this short (a chat message, not a file).
const MAX_SCAN := 600


## The code for `addresses` (IPv4 or IPv6, at most MAX_ADDRESSES, in the
## order to try) and `port`; "" if none is valid. `answer`: a friend's answer
## code instead of an invite.
static func encode(addresses: PackedStringArray, port: int, answer: bool = false) -> String:
	var list := PackedStringArray()
	for a in addresses:
		if _packable(a) and not list.has(a) and list.size() < MAX_ADDRESSES:
			list.append(a)
	if list.is_empty() or port < MIN_PORT or port > 65535:
		return ""
	var version := ANSWER_VERSION if answer else VERSION
	var bytes := PackedByteArray([(version << 4) | list.size(), 0, port >> 8, port & 0xff])
	for i in list.size():
		if list[i].contains(":"):
			bytes[1] |= 1 << i
			bytes.append_array(_v6_bytes(list[i]))
		else:
			for part in list[i].split("."):
				bytes.append(int(part))
	bytes.append(_crc8(bytes))
	return _group(_base32(bytes))


## {addresses: PackedStringArray, port: int, answer: bool} from a code, or {}
## if it is not one (wrong letters, a typo the check catches, another version).
static func decode(code: String) -> Dictionary:
	var bytes := _unbase32(_clean(code))
	if bytes.size() < 9:
		return {}
	var count := bytes[0] & 0x0f
	var version := bytes[0] >> 4
	if (version != VERSION and version != ANSWER_VERSION) or count < 1 or count > MAX_ADDRESSES:
		return {}
	var size := 4
	for i in count:
		size += 16 if bytes[1] & (1 << i) else 4
	# Base32 pads the last character with zero bits: at most one spare byte.
	if bytes.size() < size + 1 or bytes.size() > size + 2:
		return {}
	if bytes.size() == size + 2 and bytes[size + 1] != 0:
		return {}
	if _crc8(bytes.slice(0, size)) != bytes[size]:
		return {}
	var port := (bytes[2] << 8) | bytes[3]
	if port < MIN_PORT:
		return {}
	var out := PackedStringArray()
	var at := 4
	for i in count:
		if bytes[1] & (1 << i):
			out.append(_v6_text(bytes.slice(at, at + 16)))
			at += 16
		else:
			out.append("%d.%d.%d.%d" % [bytes[at], bytes[at + 1], bytes[at + 2], bytes[at + 3]])
			at += 4
	return {"addresses": out, "port": port, "answer": version == ANSWER_VERSION}


## What a player typed to join: an invite code or a plain address (with or
## without a port). {addresses, port, code: bool, answer: bool}, or {} if it
## is neither (answer: a friend's answer code, which goes to the host instead).
static func parse(text: String, default_port: int) -> Dictionary:
	var t := text.strip_edges()
	if t.is_empty():
		return {}
	var squeezed := t.replace(" ", "").replace("-", "")
	if not t.contains(".") and not t.contains(":") and squeezed.length() >= 12:
		var d := decode(t)
		if d.is_empty():
			return {}
		d["code"] = true
		return d
	if t.contains(" "):
		return {}
	var port := default_port
	var address := t
	if t.begins_with("["):
		# [IPv6]:port or [IPv6]
		var close := t.find("]")
		if close < 0:
			return {}
		address = t.substr(1, close - 1)
		var rest := t.substr(close + 1)
		if rest.begins_with(":"):
			port = _port(rest.substr(1))
		elif not rest.is_empty():
			return {}
	elif t.count(":") == 1:
		address = t.get_slice(":", 0)
		port = _port(t.get_slice(":", 1))
	if port < 0:
		return {}
	if address.contains(":"):
		if not address.is_valid_ip_address():
			return {}
	elif not address.is_valid_ip_address() and not _host_name(address):
		return {}
	return {"addresses": PackedStringArray([address]), "port": port, "code": false, "answer": false}


## A friend's answer code somewhere in `text` (a chat message copied whole:
## "here you go: XXXXX-XXXXX-…"), or "" if there is none.
static func find_answer(text: String) -> String:
	if text.length() > MAX_SCAN:
		return ""
	var t := text.strip_edges()
	var whole := decode(t) if not t.contains(".") and not t.contains(":") else {}
	if whole.get("answer", false):
		return t
	for word in t.replace("\n", " ").replace("\t", " ").replace("\r", " ").split(" ", false):
		var w := word.strip_edges().trim_suffix(".").trim_suffix(",").trim_suffix("!")
		if w.length() >= 12 and not w.contains(":") and not w.contains("."):
			if decode(w).get("answer", false):
				return w
	return ""


# --- Addresses -------------------------------------------------------------------

static func is_private_v4(ip: String) -> bool:
	var p := ip.split(".")
	if p.size() != 4:
		return false
	var a := int(p[0])
	var b := int(p[1])
	return a == 10 or (a == 172 and b >= 16 and b <= 31) or (a == 192 and b == 168)


## 100.64.0.0/10: an internet line shared by many (CGNAT), or a VPN such as
## Tailscale.
static func is_shared_v4(ip: String) -> bool:
	var p := ip.split(".")
	return p.size() == 4 and int(p[0]) == 100 and int(p[1]) >= 64 and int(p[1]) <= 127


## A public IPv4 address, reachable from the internet when the port is open.
static func is_public_v4(ip: String) -> bool:
	if not ip.is_valid_ip_address() or ip.contains(":"):
		return false
	var a := int(ip.get_slice(".", 0))
	return not (is_private_v4(ip) or is_shared_v4(ip) or a == 0 or a == 127 or a >= 224
		or ip.begins_with("169.254."))


## A global IPv6 address (2000::/3): no NAT in front of it.
static func is_global_v6(ip: String) -> bool:
	if not ip.contains(":") or not ip.is_valid_ip_address():
		return false
	var first := ip.get_slice(":", 0).hex_to_int() if ip.get_slice(":", 0) != "" else 0
	return first >= 0x2000 and first <= 0x3fff


## The addresses to put in the invite, in the order the friend should try
## them: the internet address the router opened (if any), VPN addresses, the
## IPv6 addresses the computer sends from (`v6_sources`, NetAddresses.ipv6();
## without it the first global ones of `local`), the home network addresses.
## `local` is this machine's addresses (IP.get_local_addresses()).
static func candidates(external_v4: String, local: PackedStringArray,
		v6_sources: PackedStringArray = PackedStringArray()) -> PackedStringArray:
	var out := PackedStringArray()
	if is_public_v4(external_v4):
		out.append(external_v4)
	var vpn := PackedStringArray()
	var v6 := PackedStringArray()
	var lan := PackedStringArray()
	for a in local:
		if is_shared_v4(a):
			vpn.append(a)
		elif is_global_v6(a):
			v6.append(a)
		elif is_private_v4(a):
			lan.append(a)
	lan.sort()
	var v6_in := PackedStringArray()
	for a in v6_sources:
		if is_global_v6(a) and not v6_in.has(a):
			v6_in.append(a)
	if v6_in.is_empty():
		v6_in = v6
	for a in vpn.slice(0, 1) + v6_in.slice(0, V6_IN_INVITE) + lan:
		if out.size() < MAX_ADDRESSES and not out.has(a):
			out.append(a)
	return out


# --- Encoding helpers --------------------------------------------------------------

## Plain IPv4 or IPv6 (not the mixed form "::ffff:1.2.3.4").
static func _packable(ip: String) -> bool:
	return ip.is_valid_ip_address() and not (ip.contains(":") and ip.contains("."))


static func _port(text: String) -> int:
	if not text.is_valid_int():
		return -1
	var p := text.to_int()
	return p if p >= MIN_PORT and p <= 65535 else -1


static func _host_name(name: String) -> bool:
	if name.length() > 253 or name.begins_with(".") or name.ends_with(".") or name.begins_with("-"):
		return false
	for c in name:
		if not (c.is_valid_identifier() or c == "." or c == "-" or c.is_valid_int()):
			return false
	return true


## Typing slips: lower case, spaces and dashes, O for 0, I or L for 1.
static func _clean(code: String) -> String:
	var t := code.to_upper().replace(" ", "").replace("-", "").replace("\t", "")
	return t.replace("O", "0").replace("I", "1").replace("L", "1")


static func _base32(bytes: PackedByteArray) -> String:
	var out := ""
	var buffer := 0
	var bits := 0
	for b in bytes:
		buffer = (buffer << 8) | b
		bits += 8
		while bits >= 5:
			bits -= 5
			out += ALPHABET[(buffer >> bits) & 31]
	if bits > 0:
		out += ALPHABET[(buffer << (5 - bits)) & 31]
	return out


static func _unbase32(text: String) -> PackedByteArray:
	var out := PackedByteArray()
	var buffer := 0
	var bits := 0
	for c in text:
		var v := ALPHABET.find(c)
		if v < 0:
			return PackedByteArray()
		buffer = ((buffer << 5) | v) & 0xffff
		bits += 5
		if bits >= 8:
			bits -= 8
			out.append((buffer >> bits) & 0xff)
	return out


static func _group(text: String) -> String:
	var parts := PackedStringArray()
	for i in range(0, text.length(), GROUP):
		parts.append(text.substr(i, GROUP))
	return "-".join(parts)


## CRC-8 (polynomial 0x07): any one wrong character changes it.
static func _crc8(bytes: PackedByteArray) -> int:
	var crc := 0
	for b in bytes:
		crc ^= b
		for i in 8:
			crc = ((crc << 1) ^ 0x07) & 0xff if crc & 0x80 else (crc << 1) & 0xff
	return crc


static func _v6_bytes(ip: String) -> PackedByteArray:
	var head := ip.get_slice("%", 0)
	var halves := head.split("::")
	var left := PackedStringArray() if halves[0] == "" else halves[0].split(":")
	var right := PackedStringArray()
	if halves.size() > 1 and halves[1] != "":
		right = halves[1].split(":")
	var groups := PackedStringArray(left)
	for i in 8 - left.size() - right.size():
		groups.append("0")
	groups.append_array(right)
	var out := PackedByteArray()
	for g in groups:
		var v := g.hex_to_int() if g != "" else 0
		out.append(v >> 8)
		out.append(v & 0xff)
	return out


## The shortest form (the longest run of zero groups as "::").
static func _v6_text(bytes: PackedByteArray) -> String:
	var g: Array[int] = []
	for i in 8:
		g.append((bytes[i * 2] << 8) | bytes[i * 2 + 1])
	var best := -1
	var best_len := 1
	var i := 0
	while i < 8:
		if g[i] == 0:
			var j := i
			while j < 8 and g[j] == 0:
				j += 1
			if j - i > best_len:
				best = i
				best_len = j - i
			i = j
		else:
			i += 1
	var parts := PackedStringArray()
	for k in 8:
		if best >= 0 and k >= best and k < best + best_len:
			if k == best:
				parts.append("")
			continue
		parts.append("%x" % g[k])
	var text := ":".join(parts)
	if best == 0:
		text = ":" + text
	if best >= 0 and best + best_len == 8:
		text += ":"
	return text
