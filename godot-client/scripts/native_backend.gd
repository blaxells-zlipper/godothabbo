extends Node
signal request_started(method: String,id: int)
signal request_finished(method: String,id: int,elapsed_ms: int,ok: bool)
signal event_received(topic: String, data: Dictionary)
## Dedicated Godot service connection; tickets and responses stay in memory.
var socket := WebSocketPeer.new()
var configured := false
var online := false
var generation := 0
var sequence := 1
var ticket := ""
var pending: Dictionary = {}
var replies: Dictionary = {}
var sent_methods: Array[String] = []
var opened := 0
var request_timings: Array = []
const MAX_RESPONSE := 2*1024*1024
const MAX_EXPANDED_RESPONSE := 8*1024*1024
const BACKGROUND_PACKET_SIZE := 96*1024
var decode_task := -1
var decode_generation := -1
var decoded: Array = [null]

func _exit_tree() -> void:
	if decode_task >= 0:
		WorkerThreadPool.wait_for_task_completion(decode_task)
		decode_task = -1
		decoded[0] = null

func reset() -> void:
	generation += 1; configured = false; online = false; ticket = ""
	socket.close(); socket = WebSocketPeer.new()
	pending.clear(); replies.clear(); sent_methods.clear(); sequence = 1

func connect_session(settings: Dictionary) -> void:
	reset()
	if settings.is_empty(): return
	configured = true; ticket = str(settings.get("ticket",""))
	opened = Time.get_ticks_msec()
	socket.inbound_buffer_size = MAX_RESPONSE; socket.outbound_buffer_size = 65536
	socket.connect_to_url(str(settings.get("url","ws://127.0.0.1:2110")))

func connect_authentication(url: String) -> void:
	connect_session({"url":url})

func _process(_delta: float) -> void:
	var token := generation
	socket.poll()
	var state := socket.get_ready_state()
	if state == WebSocketPeer.STATE_OPEN and not ticket.is_empty():
		socket.send_text(JSON.stringify({"id":1,"method":"authenticate","params":{"ticket":ticket}})); ticket = ""
	if decode_task >= 0:
		if not WorkerThreadPool.is_task_completed(decode_task):return
		WorkerThreadPool.wait_for_task_completion(decode_task)
		decode_task = -1
		var packet: Variant = decoded[0]
		decoded[0] = null
		if decode_generation == token:receive_packet(packet)
		if token != generation:return
	for n in range(mini(32,socket.get_available_packet_count())):
		var bytes := socket.get_packet()
		if bytes.size() > MAX_RESPONSE or not socket.was_string_packet(): socket.close(1008,"invalid_response"); online = false; return
		if bytes.size() >= BACKGROUND_PACKET_SIZE:
			var output := decoded
			var authenticated := online
			decode_generation = token
			# Apply this packet before reading newer packets so world views, moves
			# and room revisions retain socket order. Only parsing runs off-thread.
			decode_task = WorkerThreadPool.add_task(func():output[0] = decode_packet(bytes,authenticated))
			break
		receive_packet(decode_packet(bytes,online))
		if token != generation:return
	if state != WebSocketPeer.STATE_OPEN:online = false

func receive_packet(data: Variant) -> void:
	if not data is Dictionary:return
	if data.get("event") is String and data.get("data") is Dictionary:
		event_received.emit(data.event,data.data)
		return
	if not data.get("result") is Dictionary:return
	var id := int(data.get("id",0))
	if id == 1:online = data.result.get("authenticated",false)
	elif pending.has(id):replies[id] = data.result

static func decode_packet(bytes: PackedByteArray, authenticated: bool) -> Variant:
	var data: Variant = JSON.parse_string(bytes.get_string_from_utf8())
	if authenticated and data is Dictionary and data.get("encoding") == "gzip" and not data.get("result") is Dictionary:
		data.result = unpack_reply(data)
	return data

static func unpack_reply(data: Dictionary) -> Dictionary:
	var count: Variant = data.get("bytes")
	if not (count is int or count is float) or not is_finite(float(count)) or float(count)!=floorf(float(count)) or int(count)<2 or int(count)>MAX_EXPANDED_RESPONSE or not data.get("payload") is String:return {"error":"invalid_compressed_response"}
	var encoded := Marshalls.base64_to_raw(str(data.payload))
	if encoded.is_empty():return {"error":"invalid_compressed_response"}
	var raw := encoded.decompress(int(count),FileAccess.COMPRESSION_GZIP)
	if raw.size()!=int(count):return {"error":"invalid_compressed_response"}
	var result: Variant = JSON.parse_string(raw.get_string_from_utf8())
	return result if result is Dictionary else {"error":"invalid_compressed_response"}

func authentication_request(method: String, params: Dictionary = {}) -> Dictionary:
	if method not in ["auth.login","auth.two-factor","auth.status","auth.register","auth.recover.request","auth.recover.complete"]: params.clear(); return {"error":"invalid_authentication_method"}
	return await request(method,params,true)
func request(method: String, params: Dictionary = {}, before_authentication := false) -> Dictionary:
	var token := generation
	var started := Time.get_ticks_msec()
	var until := Time.get_ticks_msec()+6000
	while configured and socket.get_ready_state() in [WebSocketPeer.STATE_CONNECTING,WebSocketPeer.STATE_OPEN] and (socket.get_ready_state() != WebSocketPeer.STATE_OPEN if before_authentication else not online) and Time.get_ticks_msec() < until:
		if token != generation: params.erase("password"); return {"cancelled":true,"error":"La sesión cambió."}
		await get_tree().process_frame
	if token != generation: params.erase("password"); return {"cancelled":true,"error":"La sesión cambió."}
	if socket.get_ready_state() != WebSocketPeer.STATE_OPEN or (not before_authentication and not online): params.erase("password"); return {"error":"El servidor Godot no está disponible."}
	sequence += 1; var id := sequence
	pending[id] = method; sent_methods.append(method)
	if sent_methods.size() > 128: sent_methods.pop_front()
	request_started.emit(method,id)
	var result := socket.send_text(JSON.stringify({"id":id,"method":method,"params":params}))
	for key in ["password","newPassword","confirmation","code"]:params.erase(key)
	if result != OK: pending.erase(id);request_finished.emit(method,id,Time.get_ticks_msec()-started,false);return {"error":"No se pudo enviar la acción al servidor Godot."}
	until = Time.get_ticks_msec()+12000
	while token == generation:
		if replies.has(id):
			var response: Dictionary = replies[id]; replies.erase(id); pending.erase(id)
			var elapsed := Time.get_ticks_msec()-started
			request_finished.emit(method,id,elapsed,not response.has("error"))
			request_timings.append({"method":method,"elapsedMs":elapsed,"error":response.get("error","")})
			if request_timings.size() > 64:request_timings.pop_front()
			if elapsed > 2000:print("NATIVE_REQUEST slow method=",method," elapsed_ms=",elapsed," error=",response.get("error","none"))
			if before_authentication and response.get("authenticated",false) and socket.get_ready_state() == WebSocketPeer.STATE_OPEN: online = true
			return response
		if socket.get_ready_state() != WebSocketPeer.STATE_OPEN or (not before_authentication and not online) or Time.get_ticks_msec() >= until:break
		await get_tree().process_frame
	if token == generation:
		pending.erase(id)
		replies.erase(id)
		request_timings.append({"method":method,"elapsedMs":Time.get_ticks_msec()-started,"unconfirmed":true})
		if request_timings.size() > 64:request_timings.pop_front()
	if token == generation:request_finished.emit(method,id,Time.get_ticks_msec()-started,false)
	if token == generation:print("NATIVE_REQUEST unconfirmed method=",method," elapsed_ms=",Time.get_ticks_msec()-started," socket_state=",socket.get_ready_state())
	return {"cancelled":token != generation,"error":"La sesión cambió." if token != generation else "No se confirmó la acción; actualiza el estado antes de repetirla."}
