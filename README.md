# Invite Code for Godot

Let players join a friend's game with a short code. It uses Godot's built-in ENet multiplayer, peer to peer, with no relay server to run or pay for.

```
XXXXX-XXXXX-XXXXX
```

The code holds the host's addresses and port. The friend's game tries them one by one: the internet address (if the router opened the port), a VPN address such as Tailscale, IPv6, then the home network.

- **Easy to type.** Lower case, spaces, O for 0 and I or L for 1 are all fine, and a checksum catches typos.
- **Opens the router port** through UPnP while you host, and closes it afterwards.
- **Can work without UPnP** when both players have internet IPv6: the friend sends back an answer code, and the host's game opens its own firewall towards them.
- **Pure GDScript.** No dependencies, no editor plugin to enable.

## Status

New, extracted from a co-op game in development. Tested with Godot 4.8 on Windows, on one computer. **It has not yet been tested between two separate home networks.** Reports from real networks are very welcome.

## Install

Copy `addons/invite_code` into your project's `addons` folder.

## Use

Add an `InviteSession` node to a scene that stays loaded while you play.

```gdscript
@onready var session: InviteSession = $InviteSession

func _ready() -> void:
	session.code_changed.connect(func(code): $Code.text = code)
	session.joined.connect(func(): print("In the game"))
	session.join_failed.connect(func(): print("Could not reach the host"))
	session.answer_needed.connect(func(answer): $Code.text = answer)

func host_game() -> void:
	session.host()

func join_game(text: String) -> void:
	if session.join(text) != OK:
		print("That is not an invite code")

# The host pastes the answer code a friend sent back.
func let_friend_in(text: String) -> void:
	session.let_in(text)
```

After that it is ordinary Godot multiplayer: RPCs, `MultiplayerSpawner` and `multiplayer.peer_connected` work as usual.

`code_changed` can fire again while hosting, for example when the router opens the port a few seconds later. Always show the latest code.

To try the demo, open this folder in Godot and run it twice. Press **Host** in one window, copy the code, and join from the other.

### Settings

| Property | Default | |
|---|---|---|
| `port` | 24575 | UDP port to host on |
| `max_clients` | 8 | Friends at once, not counting the host |
| `use_upnp` | true | Ask the router to open the port |
| `upnp_description` | "Godot game" | Name shown in the router |
| `attempt_time` | 4 s | How long each address gets to answer |
| `knock_time` | 180 s | How long a friend keeps trying after getting an answer code |
| `let_in_time` | 120 s | How long the host keeps a way open |

`InviteCode`, `NetAddresses` and `PortOpener` can also be used on their own.

## When it cannot connect

There is no relay, so some pairs of networks will not connect. At least one of these must be true:

- both players are on the same home network or VPN
- the host's router allows UPnP, or the port was forwarded by hand, and the host has a public IPv4 address
- both players have internet IPv6

With a hand-forwarded port, the code does not include the public IPv4 address. The friend can join with `address:port` instead.

## Privacy and security

- **A code contains the host's IP addresses**, and an answer code the friend's. They are packed, not encrypted. Share them only with people you trust, not on a stream or a public page.
- Anyone with the code can connect. Check who joins if that matters for your game.
- ENet traffic is not encrypted by this add-on.

## Tests

```
godot --headless --path . --import
godot --headless --path . res://tests/tests.tscn
```

They run on loopback and never contact a router.

## License

[MIT](LICENSE)
