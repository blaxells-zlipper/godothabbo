extends RefCounted
## Bounded SMTP transport. Credentials only cross TLS, except an explicitly
## configured loopback QA receiver. No shell, PHP or web mail endpoint.
var tree: SceneTree
var config: Dictionary
var tcp: StreamPeerTCP
var stream: StreamPeer
var tls: StreamPeerTLS
var buffer := ""
func _init(scene_tree: SceneTree, settings: Dictionary):tree = scene_tree;config = settings
func reply() -> int:
	var deadline := Time.get_ticks_msec()+6000
	while Time.get_ticks_msec() < deadline:
		tcp.poll()
		if tls != null:tls.poll()
		if tcp.get_status() != StreamPeerTCP.STATUS_CONNECTED:return 0
		var available := stream.get_available_bytes()
		if available:
			var data := stream.get_data(available)
			if data[0] != OK:return 0
			buffer += data[1].get_string_from_ascii()
			if buffer.length() > 16384:return 0
		while buffer.contains("\r\n"):
			var end := buffer.find("\r\n");var line := buffer.left(end);buffer = buffer.substr(end+2)
			if line.length() >= 4 and line.substr(3,1) == " ":return int(line.left(3))
		await tree.process_frame
	return 0
func command(line: String, expected: int) -> bool:
	return stream.put_data((line+"\r\n").to_utf8_buffer()) == OK and await reply() == expected
func deliver(to: String, code: String) -> bool:
	var host := str(config.get("host",""));var sender := str(config.get("from",""))
	if host.is_empty() or not preload("res://account_rules.gd").email(sender):return false
	var local_qa := bool(config.get("allow_loopback_plaintext",false)) and host in ["127.0.0.1","::1"]
	tcp = StreamPeerTCP.new();stream = tcp
	if tcp.connect_to_host(host,int(config.get("port",587))) != OK:return false
	var until := Time.get_ticks_msec()+6000
	while tcp.get_status() == StreamPeerTCP.STATUS_CONNECTING and Time.get_ticks_msec() < until:tcp.poll();await tree.process_frame
	var success := await exchange(to,code,sender,host,local_qa)
	tcp.disconnect_from_host();return success
func exchange(to: String, code: String, sender: String, host: String, local_qa: bool) -> bool:
	if await reply() != 220 or not await command("EHLO hitty.local",250):return false
	if not local_qa:
		if not await command("STARTTLS",220):return false
		tls = StreamPeerTLS.new()
		if tls.connect_to_stream(tcp,host,TLSOptions.client()) != OK:return false
		var until := Time.get_ticks_msec()+6000
		while tls.get_status() == StreamPeerTLS.STATUS_HANDSHAKING and Time.get_ticks_msec() < until:tls.poll();await tree.process_frame
		if tls.get_status() != StreamPeerTLS.STATUS_CONNECTED:return false
		stream = tls
		if not await command("EHLO hitty.local",250):return false
	var username := str(config.get("username",""))
	if not username.is_empty():
		if not await command("AUTH LOGIN",334):return false
		if not await command(Marshalls.raw_to_base64(username.to_utf8_buffer()),334):return false
		if not await command(Marshalls.raw_to_base64(str(config.get("password","")).to_utf8_buffer()),235):return false
	if not await command("MAIL FROM:<"+sender+">",250) or not await command("RCPT TO:<"+to+">",250) or not await command("DATA",354):return false
	var message := "From: "+sender+"\r\nTo: "+to+"\r\nSubject: Hitty - Recuperacion de cuenta\r\nMIME-Version: 1.0\r\nContent-Type: text/plain; charset=UTF-8\r\n\r\nTu codigo de recuperacion es: "+code+"\r\nCaduca en 12 horas.\r\n."
	if not await command(message,250):return false
	await command("QUIT",221);return true
