extends Node
const Protocol = preload("res://scripts/protocol.gd")
signal packet(header: int, reader)
signal state_changed(text: String)
signal authenticated
signal disconnected
var socket: WebSocketPeer
var pending := PackedByteArray()
var ticket := ""
var connected := false
var online := false
var packets_received := 0
var opened_at := 0
var disconnect_code := 0
var retryable := true

func login(url: String, sso: String) -> void:
	close()
	if OS.has_feature("hitty_native"):
		state_changed.emit("Esta versión usa únicamente el acceso nativo de Godot.")
		return
	retryable = true; disconnect_code = 0
	ticket = sso.strip_edges()
	if ticket.is_empty():
		state_changed.emit("Falta el ticket de sesión del hotel.")
		return
	socket = WebSocketPeer.new()
	socket.handshake_headers = PackedStringArray(["Origin: http://127.0.0.1:8081"])
	# The legacy server still sends a full 3200x1600 height-map packet in
	# addition to its compact streamed map. It exceeds the usual 8 MiB limit.
	socket.inbound_buffer_size = 64 * 1024 * 1024
	socket.max_queued_packets = 65536
	socket.outbound_buffer_size = 1024 * 1024
	var error := socket.connect_to_url(url)
	if error != OK:
		state_changed.emit("No se pudo abrir la conexión (%d)." % error)
		socket = null
	else:
		opened_at = Time.get_ticks_msec()
		state_changed.emit("Conectando al servidor…")

func close() -> void:
	if socket:
		socket.close()
	socket = null
	connected = false
	online = false
	ticket = ""
	pending.clear()

func send(header: int, fields: Array = []) -> void:
	if socket and socket.get_ready_state() == WebSocketPeer.STATE_OPEN:
		socket.send(Protocol.encode(header,fields),WebSocketPeer.WRITE_MODE_BINARY)

func _process(_delta: float) -> void:
	if socket == null:
		return
	socket.poll()
	var state := socket.get_ready_state()
	if state == WebSocketPeer.STATE_OPEN:
		if not connected:
			connected = true
			send(4000,["NITRO-1-6-6","HTML5",2,1])
			send(2490,["godot-hitty-"+OS.get_unique_id().sha256_text().substr(0,24),"Godot","WIN"])
			send(2419,[ticket,0])
			ticket = ""
			state_changed.emit("Validando sesión…")
		while socket.get_available_packet_count() > 0:
			pending.append_array(socket.get_packet())
		consume()
		if socket != null and not online and Time.get_ticks_msec()-opened_at > 15000:
			close(); state_changed.emit("La validación de sesión tardó demasiado."); disconnected.emit()
	elif state == WebSocketPeer.STATE_CLOSED:
		var code := socket.get_close_code()
		disconnect_code = code
		close()
		state_changed.emit("Desconectado (%d)." % code)
		disconnected.emit()
	elif Time.get_ticks_msec() - opened_at > 15000:
		close()
		state_changed.emit("El servidor no respondió en 15 segundos.")
		disconnected.emit()

func consume() -> void:
	var current_socket = socket
	var offset := 0
	while pending.size() - offset >= 4:
		var length: int = (int(pending[offset])<<24)|(int(pending[offset+1])<<16)|(int(pending[offset+2])<<8)|int(pending[offset+3])
		if length < 2 or length > 64 * 1024 * 1024:
			close()
			state_changed.emit("Paquete inválido; conexión cerrada.")
			retryable = false
			disconnected.emit()
			return
		if pending.size() - offset < length + 4:
			break
		var reader = Protocol.new(pending.slice(offset+4,offset+4+length))
		var header: int = reader.short()
		packets_received += 1
		if header == 3928:
			send(2596)
		elif header == 2491:
			online = true
			state_changed.emit("Conectado al mundo compartido")
			send(357)
			authenticated.emit()
		packet.emit(header,reader)
		if socket != current_socket: return
		offset += length + 4
	if offset > 0:
		pending = pending.slice(offset)
