extends Node
## Native messenger uses the same authenticated transport as staged rooms.
var game
var backend
var generation := 0
var dirty := false
var loading := false
var reload_sequence := 0
var presence_during_reload: Dictionary = {}
var privacy: Dictionary = {}
var categories: Array = []
var selected_category := -1
var inbox_dirty := false
var inbox_loading := false
var inbox_retry_at := 0
var displayed_inbox: Dictionary = {}
var outgoing: Dictionary = {}

func _ready() -> void: backend.event_received.connect(receive)
func reset() -> void:
	generation += 1; dirty = false; loading = false; privacy.clear();categories.clear();selected_category = -1
	presence_during_reload.clear()
	inbox_dirty = false;inbox_loading = false;inbox_retry_at = 0;displayed_inbox.clear();outgoing.clear()
	game.services.friends.clear(); game.services.requests.clear(); game.services.refresh_friends()
	game.services.conversations.clear()
	for key in game.services.windows.keys():
		if str(key).begins_with("im_") or key in ["friends","friend_search","friend_categories"]:
			if is_instance_valid(game.services.windows[key]): game.services.windows[key].queue_free()
			game.services.windows.erase(key); game.services.views.erase(key)
func activate() -> void: dirty = true;inbox_dirty = true
func _process(_delta: float) -> void:
	if not game.native_room.enabled or not backend.online:return
	if dirty and not loading:reload()
	if inbox_dirty and not inbox_loading and Time.get_ticks_msec()>=inbox_retry_at:drain_inbox()

func reload() -> Dictionary:
	if not game.native_room.enabled: return {"cancelled":true}
	loading = true; dirty = false; var token := generation
	presence_during_reload.clear()
	reload_sequence += 1; var sequence := reload_sequence
	var result: Dictionary = await backend.request("friends.state")
	if token != generation or sequence != reload_sequence or not game.native_room.enabled: return {"cancelled":true}
	loading = false
	if result.has("error"):
		presence_during_reload.clear()
		game.status.text = message(str(result.error)); return result
	game.services.friends.clear(); game.services.requests.clear()
	for friend in result.friends: game.services.friends[int(friend.id)] = friend
	for request in result.requests: game.services.requests[int(request.id)] = request
	for id in presence_during_reload:apply_presence(int(id),presence_during_reload[id])
	presence_during_reload.clear()
	privacy = {"blockRequests":bool(result.blockRequests),"blockFollowing":bool(result.blockFollowing)}
	categories = result.get("categories",[])
	if selected_category>0 and not categories.any(func(entry):return int(entry.id)==selected_category):selected_category=0
	var selector = game.services.views.get("friend_category")
	if is_instance_valid(selector):
		selector.clear();selector.add_item("Todos");selector.set_item_metadata(0,-1);selector.add_item("Sin categoría");selector.set_item_metadata(1,0)
		for category in categories:selector.add_item(str(category.name));selector.set_item_metadata(selector.item_count-1,int(category.id))
		for index in range(selector.item_count):
			if int(selector.get_item_metadata(index)) == selected_category:selector.select(index)
	game.services.refresh_friends()
	for key in ["blockRequests","blockFollowing"]:
		var toggle = game.services.views.get("social_"+key)
		if is_instance_valid(toggle): toggle.set_pressed_no_signal(privacy[key])
	return result

func apply_presence(id: int,data: Dictionary) -> void:
	if not game.services.friends.has(id):return
	var friend: Dictionary = game.services.friends[id]
	friend.online = bool(data.online)
	friend.native = bool(data.online)
	friend.inRoom = bool(data.inRoom)

static func message(error: String) -> String:
	if error=="invalid_friend_category_name":return "Escribe un nombre de 1 a 25 caracteres para la categoría."
	if error=="friend_category_not_found":return "Esa categoría ya no está disponible."
	if error=="invalid_friend_category":return "Selecciona una categoría."
	return {"friend_not_found":"No se encontró a ese jugador.","friend_requests_blocked":"Ese jugador no acepta solicitudes de amistad.","friend_limit_reached":"Tu lista de amigos está llena.","recipient_friend_limit_reached":"La lista de amigos de ese jugador está llena.","cannot_friend_self":"No puedes enviarte una solicitud a ti mismo.","friendship_required":"Primero tenéis que ser amigos.","friend_request_required":"Ya no hay una solicitud pendiente.","private_message_rate_limited":"Espera un momento antes de enviar otro mensaje.","account_muted":"Tu cuenta está silenciada.","friend_offline":"Ese amigo está desconectado.","friend_not_in_room":"Ese amigo todavía no está en una sala.","friend_following_blocked":"Ese amigo no permite que lo sigan.","account_owned_by_legacy_service":"Ese jugador sigue en el emulador; esta operación aún no puede cruzar entre ambos servidores.","database_commit_uncertain":"No se confirmó el guardado. Actualiza tu lista antes de repetir la operación."}.get(error,"No se pudo completar la operación de amigos.")

func action(method: String, params: Dictionary = {}) -> Dictionary:
	var token := generation
	var result: Dictionary = await backend.request("friends."+method,params)
	if token != generation or not game.native_room.enabled: return {"cancelled":true}
	if result.has("error"): game.services.notify(message(str(result.error)))
	else: dirty = true
	return result

func send_message(id: int, text: String) -> Dictionary:
	var token := generation
	var owner := int(game.self_id)
	if owner <= 0 or id <= 0:return {"error":"native_social_session_required"}
	var identity := str(id)+":"+text.sha256_text()
	if outgoing.get(identity,{}).get("busy",false):return {"error":"private_message_in_progress"}
	var path := ProjectSettings.globalize_path("user://native-im-%d-%s.txt" % [owner,identity.sha256_text()])
	var key := pending_message_key(path)
	if key.is_empty():
		game.services.notify("No se pudo guardar la confirmación del mensaje.")
		return {"error":"private_message_journal_unavailable"}
	outgoing[identity] = {"busy":true}
	var result: Dictionary = await backend.request("friends.message",{"userId":id,"message":text,"request":key})
	if token != generation or not game.native_room.enabled: return {"cancelled":true}
	outgoing.erase(identity)
	if str(result.get("error","")) not in ["database_commit_uncertain","database_unavailable","No se confirmó la acción; actualiza el estado antes de repetirla.","El servidor Godot no está disponible.","La sesión cambió."] and FileAccess.get_file_as_string(path) == key:
		DirAccess.remove_absolute(path)
	if result.has("error"): game.services.notify(message(str(result.error)))
	elif result.get("queued",false):
		game.services.append_message(id,("Yo · guardado: " if result.get("offline",false) else "Yo: ")+str(result.get("message",text)))
	elif not result.get("delivered",false): game.services.notify("Ese amigo está desconectado. El mensaje no se entregó.")
	else: game.services.append_message(id,"Yo: "+str(result.message))
	return result

static func pending_message_key(path: String) -> String:
	if FileAccess.file_exists(path):
		var existing := FileAccess.get_file_as_string(path)
		if existing.begins_with("im-") and existing.length() == 27 and existing.substr(3).is_valid_hex_number(false):return existing
		return ""
	var key := "im-"+Crypto.new().generate_random_bytes(12).hex_encode()
	var temporary := path+".tmp-"+str(OS.get_process_id())
	var file := FileAccess.open(temporary,FileAccess.WRITE)
	if file == null:return ""
	file.store_string(key)
	file.flush()
	var saved := file.get_error() == OK
	file.close()
	if saved and DirAccess.rename_absolute(temporary,path) == OK:return key
	DirAccess.remove_absolute(temporary)
	return ""

func present_message(data: Dictionary) -> void:
	var receipt := int(data.get("messageId",0))
	if receipt>0:
		if displayed_inbox.has(receipt):return
		displayed_inbox[receipt] = true
		inbox_dirty = true
	var id := int(data.userId)
	game.services.append_message(id,str(data.name)+": "+str(data.message))
	var key := "im_"+str(id)
	if not is_instance_valid(game.services.windows.get(key)):game.services.show_conversation(id)

func drain_inbox() -> void:
	inbox_dirty = false;inbox_loading = true
	var token := generation
	var result: Dictionary = await backend.request("friends.inbox")
	if token!=generation or not game.native_room.enabled:return
	if result.has("error"):
		inbox_loading = false;inbox_dirty = true;inbox_retry_at = Time.get_ticks_msec()+3000
		return
	var ids: Array = []
	for entry in result.messages:
		present_message(entry);ids.append(int(entry.messageId))
	if not ids.is_empty():
		var acknowledged: Dictionary = await backend.request("friends.inbox.ack",{"messageIds":ids})
		if token!=generation or not game.native_room.enabled:return
		if acknowledged.has("error"):
			inbox_loading = false;inbox_dirty = true;inbox_retry_at = Time.get_ticks_msec()+3000
			return
		for id in ids:displayed_inbox.erase(id)
	inbox_loading = false;inbox_retry_at = 0
	inbox_dirty = inbox_dirty or bool(result.more)

func follow(id: int) -> Dictionary:
	var token := generation
	var result: Dictionary = await backend.request("friends.follow",{"userId":id})
	if token != generation or not game.native_room.enabled: return {"cancelled":true}
	if result.has("error"): game.services.notify(message(str(result.error))); return result
	if result.sameRoom: game.services.notify("Ya estás en la misma sala que ese amigo."); return result
	var opened: Dictionary = await game.native_room.open(int(result.roomId))
	if opened.get("error") == "room_password_required": game.services.native_room_password(int(result.roomId))
	return opened

func receive(topic: String, data: Dictionary) -> void:
	if not game.native_room.enabled: return
	match topic:
		"friends.changed","friends.resync": dirty = true
		"friends.presence":
			var id := int(data.userId)
			if loading:presence_during_reload[id] = data.duplicate()
			apply_presence(id,data)
			game.services.refresh_friends()
		"friends.message":
			present_message(data)
		"friends.inbox.changed":inbox_dirty = true
		"friends.invitation":
			var content: VBoxContainer = game.services.notify(str(data.name)+" te invita a su sala:\n"+str(data.message))
			if int(data.get("roomId",0)) > 0:game.services.button(content,"Visitar sala",func():follow(int(data.userId)))
