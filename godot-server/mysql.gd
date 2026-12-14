extends RefCounted
## MySQL protocol 4.1, native password auth and bounded UTF-8 text results.
## Queries are serialized by server.gd. No multi-statement capability is enabled.
var tree: SceneTree
var socket := StreamPeerTCP.new()
var transport: StreamPeer
var tls: StreamPeerTLS
var buffered := PackedByteArray()
var buffered_offset := 0
var sequence := 0
var error := ""
var data := PackedByteArray()
var cursor := 0
var config: Dictionary = {}
var in_transaction := false
var transaction_lost := false

func _init(scene_tree: SceneTree) -> void:
	tree = scene_tree

func fail(message: String) -> void:
	if in_transaction: transaction_lost = true
	error = message; socket.disconnect_from_host(); buffered.clear();buffered_offset = 0

func packet() -> PackedByteArray:
	var until := Time.get_ticks_msec()+8000
	while Time.get_ticks_msec() < until:
		socket.poll()
		if socket.get_status() != StreamPeerTCP.STATUS_CONNECTED: fail("database_disconnected"); return []
		if tls != null:
			tls.poll()
			if tls.get_status() != StreamPeerTLS.STATUS_CONNECTED: fail("database_tls_disconnected"); return []
		var available := transport.get_available_bytes()
		if available > 0:
			var chunk := transport.get_data(available)
			if chunk[0] != OK: fail("database_read_failed"); return []
			buffered.append_array(chunk[1])
		var remaining := buffered.size()-buffered_offset
		if remaining >= 4:
			var length := int(buffered[buffered_offset])|(int(buffered[buffered_offset+1])<<8)|(int(buffered[buffered_offset+2])<<16)
			if length > 2*1024*1024: fail("database_packet_limit"); return []
			if remaining >= length+4:
				sequence = (int(buffered[buffered_offset+3])+1)%256
				var result := buffered.slice(buffered_offset+4,buffered_offset+length+4)
				buffered_offset += length+4
				if buffered_offset == buffered.size():buffered.clear();buffered_offset = 0
				elif buffered_offset >= 65536:buffered = buffered.slice(buffered_offset);buffered_offset = 0
				return result
		await tree.process_frame
	fail("database_timeout"); return []

func send(bytes: PackedByteArray) -> bool:
	var length := bytes.size()
	var header := PackedByteArray([length&255,(length>>8)&255,(length>>16)&255,sequence&255])
	header.append_array(bytes); sequence = (sequence+1)%256
	if transport.put_data(header) != OK: fail("database_write_failed"); return false
	return true

func read_int(size: int) -> int:
	if cursor+size > data.size(): error = "database_truncated"; cursor = data.size(); return 0
	var value := 0
	for i in range(size): value |= int(data[cursor+i])<<(8*i)
	cursor += size; return value

func zero_string() -> String:
	var start := cursor
	while cursor < data.size() and data[cursor] != 0: cursor += 1
	var value := data.slice(start,cursor).get_string_from_utf8()
	cursor = mini(data.size(),cursor+1); return value

func length_number() -> int:
	var value := read_int(1)
	if value == 251: return -1
	if value == 252: return read_int(2)
	if value == 253: return read_int(3)
	if value == 254: return read_int(8)
	return value

func length_string() -> Variant:
	var length := length_number()
	if length < 0: return null
	if cursor+length > data.size(): error = "database_truncated"; return ""
	var value := data.slice(cursor,cursor+length).get_string_from_utf8(); cursor += length
	return value

static func sha1(bytes: PackedByteArray) -> PackedByteArray:
	var hash := HashingContext.new(); hash.start(HashingContext.HASH_SHA1); hash.update(bytes); return hash.finish()

static func scramble(password: String, seed: PackedByteArray) -> PackedByteArray:
	if password.is_empty(): return []
	var first := sha1(password.to_utf8_buffer())
	var input := seed.duplicate(); input.append_array(sha1(first))
	var third := sha1(input)
	for i in range(first.size()): first[i] ^= third[i]
	return first

static func scramble_sha256(password: String, seed: PackedByteArray) -> PackedByteArray:
	if password.is_empty(): return []
	var first := password.sha256_buffer()
	var hash := HashingContext.new(); hash.start(HashingContext.HASH_SHA256); hash.update(first)
	var input := hash.finish(); input.append_array(seed)
	hash.start(HashingContext.HASH_SHA256); hash.update(input); var third := hash.finish()
	for i in range(first.size()): first[i] ^= third[i]
	return first

static func little(value: int, size: int) -> PackedByteArray:
	var result := PackedByteArray()
	for i in range(size): result.append((value>>(i*8))&255)
	return result

func connect_database(settings: Dictionary) -> bool:
	config = settings; error = ""; buffered.clear();buffered_offset = 0; socket.disconnect_from_host()
	tls = null; transport = socket
	if socket.connect_to_host(str(config.host),int(config.port)) != OK: fail("database_connect_failed"); return false
	socket.set_no_delay(true)
	var until := Time.get_ticks_msec()+5000
	while socket.get_status() == StreamPeerTCP.STATUS_CONNECTING and Time.get_ticks_msec() < until:
		socket.poll(); await tree.process_frame
	if socket.get_status() == StreamPeerTCP.STATUS_CONNECTED:socket.set_no_delay(true)
	data = await packet(); cursor = 0
	if data.is_empty() or data[0] != 10: fail("database_handshake_failed"); return false
	read_int(1); zero_string(); read_int(4)
	var seed := data.slice(cursor,cursor+8); cursor += 9
	var capabilities := read_int(2); read_int(1); read_int(2); capabilities |= read_int(2)<<16
	var auth_size := read_int(1); cursor += 10
	var tail_size := maxi(13,auth_size-8)
	seed.append_array(data.slice(cursor,mini(data.size(),cursor+12)))
	cursor += tail_size
	var plugin := zero_string() if cursor < data.size() else "mysql_native_password"
	if plugin not in ["mysql_native_password","caching_sha2_password"]: fail("database_auth_plugin_unsupported"); return false
	var flags := 1|4|8|512|8192|32768|131072|524288
	if (capabilities&2048) != 0: flags |= 2048
	flags &= capabilities
	var response := little(flags,4); response.append_array(little(2*1024*1024,4)); response.append(45); response.resize(32)
	if (flags&2048) != 0:
		if not send(response): return false
		tls = StreamPeerTLS.new()
		var options: TLSOptions
		if config.has("ca"):
			var certificate := X509Certificate.new()
			if certificate.load(str(config.ca)) != OK: fail("database_ca_missing"); return false
			options = TLSOptions.client(certificate)
		else:
			# Only a loopback DB is supported until a pinned CA is provisioned.
			if str(config.host) != "127.0.0.1": fail("database_ca_required"); return false
			options = TLSOptions.client_unsafe()
		if tls.connect_to_stream(socket,str(config.get("tls_name","localhost")),options) != OK: fail("database_tls_failed"); return false
		until = Time.get_ticks_msec()+5000
		while tls.get_status() == StreamPeerTLS.STATUS_HANDSHAKING and Time.get_ticks_msec() < until:
			tls.poll(); await tree.process_frame
		if tls.get_status() != StreamPeerTLS.STATUS_CONNECTED: fail("database_tls_failed"); return false
		transport = tls
	response.append_array(str(config.user).to_utf8_buffer()); response.append(0)
	var auth := scramble_sha256(str(config.password),seed) if plugin == "caching_sha2_password" else scramble(str(config.password),seed)
	response.append(auth.size()); response.append_array(auth)
	response.append_array(str(config.database).to_utf8_buffer()); response.append(0)
	response.append_array(plugin.to_utf8_buffer()); response.append(0)
	if not send(response): return false
	data = await packet()
	if not data.is_empty() and data[0] == 254:
		cursor = 1; plugin = zero_string()
		if plugin not in ["mysql_native_password","caching_sha2_password"]: fail("database_auth_plugin_unsupported"); return false
		seed = data.slice(cursor)
		if not seed.is_empty() and seed[-1] == 0: seed.resize(seed.size()-1)
		if not send(scramble_sha256(str(config.password),seed) if plugin == "caching_sha2_password" else scramble(str(config.password),seed)): return false
		data = await packet()
	if data.size() >= 2 and data[0] == 1:
		if data[1] == 4:
			if tls == null: fail("database_secure_auth_required"); return false
			var password := str(config.password).to_utf8_buffer(); password.append(0)
			if not send(password): return false
		elif data[1] != 3: fail("database_auth_failed"); return false
		data = await packet()
	if data.is_empty() or data[0] != 0: fail("database_auth_failed"); return false
	return true

func query(sql: String) -> Dictionary:
	error = ""
	socket.poll()
	if in_transaction and (transaction_lost or socket.get_status() != StreamPeerTCP.STATUS_CONNECTED):
		transaction_lost = true
		return {"error":"database_transaction_lost"}
	if socket.get_status() != StreamPeerTCP.STATUS_CONNECTED:
		if not await connect_database(config): return {"error":error}
	sequence = 0
	var command := PackedByteArray([3]); command.append_array(sql.to_utf8_buffer())
	if not send(command): return {"error":error}
	data = await packet(); cursor = 0
	if data.is_empty(): return {"error":error}
	if data[0] == 255:
		var code := int(data[1])|(int(data[2])<<8)
		print("NATIVE_DATABASE query_rejected code=",code)
		return {"error":"database_query_rejected","code":code}
	if data[0] == 0:
		cursor = 1
		return {"affected":length_number(),"insert_id":length_number(),"rows":[]}
	var count := length_number()
	if count < 1 or count > 128: fail("database_column_limit"); return {"error":error}
	var columns: Array = []
	for n in range(count):
		data = await packet(); cursor = 0
		for i in range(4): length_string()
		columns.append(length_string())
	data = await packet()
	if data.is_empty() or data[0] != 254: fail("database_columns_invalid"); return {"error":error}
	var rows: Array = []
	while rows.size() < 10000:
		data = await packet(); cursor = 0
		if data.is_empty(): return {"error":error}
		if data[0] == 254 and data.size() < 9: return {"rows":rows}
		if data[0] == 255: return {"error":"database_result_failed"}
		var row := {}
		for column in columns: row[column] = length_string()
		if not error.is_empty(): fail(error); return {"error":error}
		rows.append(row)
	fail("database_row_limit"); return {"error":error}

func begin() -> Dictionary:
	if in_transaction: return {"error":"database_transaction_active"}
	var result := await query("START TRANSACTION")
	if not result.has("error"): in_transaction = true; transaction_lost = false
	return result

func commit() -> Dictionary:
	if not in_transaction: return {"error":"database_transaction_missing"}
	var result := await query("COMMIT")
	# A lost COMMIT acknowledgement is uncertain: never repeat the mutation.
	if result.has("error"): socket.disconnect_from_host(); buffered.clear();buffered_offset = 0
	in_transaction = false; transaction_lost = false
	return result

func rollback() -> void:
	if not in_transaction: return
	var result := await query("ROLLBACK")
	if result.has("error"): socket.disconnect_from_host(); buffered.clear();buffered_offset = 0
	in_transaction = false; transaction_lost = false

static func sql_text(value: String) -> String:
	# Hex literals are independent of SQL mode, quotes, slashes and NUL bytes.
	# A character-set introducer keeps literal coercibility (4). CONVERT has
	# coercibility 2 and conflicts with legacy columns using another collation.
	return "_utf8mb4 X'%s'" % value.to_utf8_buffer().hex_encode()
