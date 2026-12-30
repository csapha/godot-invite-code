extends Control
## A small chat: host, send the code to a friend, talk. Start it twice on one
## computer to try it (the second copy joins).

@onready var session: InviteSession = $InviteSession

var code_box: LineEdit
var join_box: LineEdit
var let_in_box: LineEdit
var chat_box: LineEdit
var status: Label
var chat_log: RichTextLabel


func _ready() -> void:
	_build()
	session.code_changed.connect(func(code: String) -> void:
		code_box.text = code
		if code == "":
			_say("This computer has no address a friend could reach."))
	session.trying.connect(func(attempt: int, total: int) -> void:
		_say("Trying address %d of %d…" % [attempt, total]))
	session.answer_needed.connect(func(answer: String) -> void:
		code_box.text = answer
		_say("The host's router keeps you out. Send this answer code to the host; still trying…"))
	session.joined.connect(func() -> void:
		code_box.text = ""
		_say("Joined."))
	session.join_failed.connect(func() -> void:
		code_box.text = ""
		_say("Could not reach the host."))
	session.disconnected.connect(func() -> void: _say("The connection to the host ended."))
	multiplayer.peer_connected.connect(func(id: int) -> void: _line("[%d is here]" % id))
	multiplayer.peer_disconnected.connect(func(id: int) -> void: _line("[%d left]" % id))
	_say("Host a game, or paste a friend's code and join.")


func _on_host() -> void:
	var err := session.host()
	if err == OK:
		_say("Hosting. Send the code to a friend.")
	else:
		_say("Could not host: %s" % error_string(err))


func _on_join() -> void:
	match session.join(join_box.text):
		OK:
			pass
		ERR_INVALID_DATA:
			_say("That is not a code or an address.")
		ERR_INVALID_PARAMETER:
			_say("That is an answer code: the host pastes it into Let In.")
		_:
			_say("Could not reach the host.")


func _on_let_in() -> void:
	match session.let_in(let_in_box.text):
		OK:
			_say("Letting your friend in…")
		ERR_UNCONFIGURED:
			_say("Host a game first.")
		ERR_INVALID_PARAMETER:
			_say("That is an invite code. Paste the answer code your friend's game shows.")
		_:
			_say("That is not an answer code.")


func _on_leave() -> void:
	session.leave()
	code_box.text = ""
	_say("Left.")


func _on_send(text: String) -> void:
	if text.strip_edges() == "" or session.state not in [InviteSession.State.HOSTING, InviteSession.State.JOINED]:
		return
	chat_box.clear()
	_chat.rpc(text)


@rpc("any_peer", "call_local", "reliable")
func _chat(text: String) -> void:
	_line("%d: %s" % [multiplayer.get_remote_sender_id(), text.left(200)])


func _say(text: String) -> void:
	status.text = text


func _line(text: String) -> void:
	chat_log.add_text(text + "\n")


# --- The window ----------------------------------------------------------------------

func _build() -> void:
	var margin := MarginContainer.new()
	margin.set_anchors_preset(Control.PRESET_FULL_RECT)
	for side: String in ["left", "top", "right", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 20)
	add_child(margin)
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 10)
	margin.add_child(column)

	var top := HBoxContainer.new()
	column.add_child(top)
	_button(top, "Host", _on_host)
	_button(top, "Leave", _on_leave)

	code_box = _row(column, "Code to send", "", "Copy", func() -> void: DisplayServer.clipboard_set(code_box.text))
	code_box.editable = false
	join_box = _row(column, "Join a friend", "Invite code or address", "Join", _on_join)
	let_in_box = _row(column, "Let a friend in", "Your friend's answer code", "Let In", _on_let_in)

	status = Label.new()
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	column.add_child(status)
	chat_log = RichTextLabel.new()
	chat_log.size_flags_vertical = Control.SIZE_EXPAND_FILL
	chat_log.scroll_following = true
	column.add_child(chat_log)
	chat_box = LineEdit.new()
	chat_box.placeholder_text = "Say something and press Enter"
	chat_box.text_submitted.connect(_on_send)
	column.add_child(chat_box)


func _row(parent: Control, title: String, hint: String, action: String, pressed: Callable) -> LineEdit:
	var row := HBoxContainer.new()
	parent.add_child(row)
	var label := Label.new()
	label.text = title
	label.custom_minimum_size.x = 130
	row.add_child(label)
	var box := LineEdit.new()
	box.placeholder_text = hint
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(box)
	_button(row, action, pressed)
	return box


func _button(parent: Control, text: String, pressed: Callable) -> void:
	var button := Button.new()
	button.text = text
	button.custom_minimum_size.x = 80
	button.pressed.connect(pressed)
	parent.add_child(button)
