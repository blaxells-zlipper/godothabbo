extends Node
## The room viewport supplies the image. The native server owns payment and storage.
const Ui = preload("res://scripts/ui_lifecycle.gd")
const Assets = preload("res://scripts/nitro_assets.gd")
const MAX_BYTES := 256 * 1024
const SHUTTER := "res://../Pack Habboworld/cdm.habboworld.be/assets/sounds/camera_shutter.mp3"
const ORIGINAL_IMAGES := "res://../Pack Habboworld/cdm.habboworld.be/assets/camera"
var game
var capture_id := ""
var capture_room := 0
var preview: Texture2D
var busy := false
var display: TextureRect
var feedback: Label
var buys: Array[Button] = []
var capture_button: Button
var wall_textures := {}
var queued_walls: Array[WeakRef] = []
var loading_walls := false
var session_generation := 0

func _ready() -> void:
	game.cms.session_reset.connect(reset)

func reset() -> void:
	session_generation+=1;capture_id="";capture_room=0;preview=null
	busy=false;display=null;feedback=null;buys.clear();capture_button=null
	wall_textures.clear();queued_walls.clear()

func open() -> void:
	if not game.cms.native.online or not game.native_room.active:
		game.status.text="Entra a una sala para usar la cámara."
		return
	var content: VBoxContainer = game.services.window("camera","Cámara",Vector2i(600,500))
	var room: int = game.current_room
	feedback=game.services.note(content,"Cargando cámara…")
	var state: Dictionary = await game.cms.native.request("camera.state")
	if not Ui.current(content) or int(game.current_room)!=room:return
	if state.has("error"):feedback.text=reason(state);return
	feedback.text="Encuadra la sala antes de capturar."
	var columns: HBoxContainer = game.services.row(content)
	columns.size_flags_vertical = Control.SIZE_EXPAND_FILL
	display=create_preview(columns)
	display.custom_minimum_size = Vector2(320,320)
	var actions := VBoxContainer.new()
	actions.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	columns.add_child(actions)
	if capture_room==room:display.texture=preview
	capture_button = game.services.button(actions,"Capturar foto",func():capture_view("photo",content))
	buys.clear()
	buys.append(game.services.button(actions,"Comprar · %d créditos y %d duckets" % [int(state.credits),int(state.points)],func():confirm("camera.buy",state)))
	buys.append(game.services.button(actions,"Publicar · %d duckets" % int(state.publishPoints),func():confirm("camera.publish",state)))
	if state.thumbnailAllowed:game.services.button(actions,"Guardar miniatura de la sala",func():capture_view("thumbnail",content))
	game.services.button(actions,"Ver miniatura",func():show_thumbnail())
	game.services.button(actions,"Galería",func():show_gallery())
	update_buttons()
	var saved := str(state.get("latestCaptureId",""))
	if (capture_room!=room or capture_id.is_empty()) and not saved.is_empty():
		var stored: Dictionary = await game.cms.native.request("camera.view",{"captureId":saved})
		if not Ui.current(content) or int(game.current_room)!=room:return
		var previous := photo_texture(stored)
		if previous!=null:
			capture_room=room;capture_id=saved;preview=previous;display.texture=previous
			update_buttons()

func update_buttons() -> void:
	if Ui.current(capture_button):capture_button.disabled = busy
	for button in buys:
		if is_instance_valid(button):button.disabled=busy or capture_id.is_empty() or int(game.current_room)!=capture_room

func confirm(method: String,state: Dictionary) -> void:
	if busy or capture_id.is_empty() or capture_room!=int(game.current_room):return
	var photo := capture_id
	var panel: VBoxContainer = game.services.window("camera_payment","Confirmar foto",Vector2i(415,210))
	if method=="camera.buy":
		game.services.note(panel,"La foto irá a Mis cosas por %d créditos y %d duckets." % [int(state.credits),int(state.points)])
	else:game.services.note(panel,"La foto aparecerá en la galería del hotel por %d duckets." % int(state.publishPoints))
	var origin := weakref(panel)
	var button: Button = game.services.button(panel,"Confirmar",func():pay(method,photo,origin))
	button.grab_focus()

func pay(method: String,photo: String,origin: WeakRef) -> void:
	if busy or capture_id!=photo or int(game.current_room)!=capture_room:return
	var generation := session_generation
	busy=true;update_buttons()
	var result: Dictionary = await game.native_economy.purchase("camera_frame" if method=="camera.buy" else "camera_gallery",{"captureId":photo,"request":"camera-"+Crypto.new().generate_random_bytes(16).hex_encode()})
	if generation != session_generation:return
	busy=false;update_buttons()
	var panel = origin.get_ref()
	if not result.has("error"):
		game.status.text="Foto guardada en Mis cosas." if method=="camera.buy" else "Foto publicada en la galería."
		if Ui.current(panel):panel.get_window().close_requested.emit()
		return
	if Ui.current(panel):game.services.note(panel,reason(result))

func capture_view(kind: String,panel: VBoxContainer,status_label: Label = null) -> void:
	if busy or int(game.current_room)<=0 or not game.native_room.active:return
	var status := status_label if status_label != null else feedback
	if DisplayServer.get_name()=="headless":
		if Ui.current(status):status.text="La captura necesita una ventana de juego visible."
		return
	var room: int = game.current_room
	var generation := session_generation
	var room_generation := int(game.native_room.generation)
	busy=true;update_buttons()
	var image := await room_image()
	if generation != session_generation:return
	if image==null or not upload_current(room,generation,room_generation):
		busy=false;update_buttons();return
	image=prepare_image(image,kind)
	if image==null:
		busy=false;update_buttons()
		if Ui.current(panel) and Ui.current(status):status.text="No se pudo capturar la sala."
		return
	game.audio.play(Assets.external(SHUTTER))
	var result := await upload(image.save_png_to_buffer(),kind,room)
	if generation != session_generation:return
	busy=false
	if not result.has("error") and kind=="photo" and upload_current(room,generation,room_generation):
		preview=ImageTexture.create_from_image(image);capture_id=str(result.captureId);capture_room=room
		if Ui.current(display):display.texture=preview
	update_buttons()
	if Ui.current(panel) and Ui.current(status):status.text=reason(result) if result.has("error") else ("Miniatura guardada." if kind=="thumbnail" else "Foto lista para comprar o publicar.")

func room_image() -> Image:
	var hud := game.ui as CanvasLayer
	var visible := hud.visible
	var open_windows: Array[Window] = []
	for node in hud.get_children():
		if node is Window and node.visible:open_windows.append(node);node.hide()
	hud.hide()
	await RenderingServer.frame_post_draw
	var capture := game.get_viewport().get_texture().get_image() as Image
	hud.visible = visible
	for win in open_windows:
		if Ui.current(win):win.show()
	return capture

static func prepare_image(source: Image,kind: String) -> Image:
	if source.is_empty():return null
	var full := source.get_size()
	var side := mini(full.x,full.y)
	if side<=0:return null
	var size := 120 if kind=="thumbnail" else 320
	var image := source.get_region(Rect2i((full-Vector2i(side,side))/2,Vector2i(side,side)))
	image.convert(Image.FORMAT_RGB8)
	image.resize(size,size,Image.INTERPOLATE_LANCZOS)
	while image.save_png_to_buffer().size()>MAX_BYTES and size>120:
		size-=40;image.resize(size,size,Image.INTERPOLATE_LANCZOS)
	return image

func upload(png: PackedByteArray,kind: String,room: int) -> Dictionary:
	var generation := session_generation
	var room_generation := int(game.native_room.generation)
	var first: Dictionary = await game.cms.native.request("camera.begin",{"bytes":png.size(),"kind":kind})
	if first.has("error"):return first
	var chunk_size := int(first.get("chunkBytes",0))
	if chunk_size<1 or chunk_size>5100 or not first.has("uploadId"):return {"error":"camera_invalid_upload"}
	var index := 0
	for offset in range(0,png.size(),chunk_size):
		if not upload_current(room,generation,room_generation):return {"error":"camera_room_session_required"}
		var values := {"uploadId":str(first.uploadId),"index":index,"data":Marshalls.raw_to_base64(png.slice(offset,offset+chunk_size))}
		var result: Dictionary = await game.cms.native.request("camera.chunk",values)
		if result.get("error")=="rate_limited":
			await get_tree().create_timer(1.0).timeout
			if not upload_current(room,generation,room_generation):return {"error":"camera_room_session_required"}
			result=await game.cms.native.request("camera.chunk",values)
		if result.has("error"):return result
		index+=1
		await get_tree().create_timer(.046).timeout
	if not upload_current(room,generation,room_generation):return {"error":"camera_room_session_required"}
	return await game.cms.native.request("camera.finish",{"uploadId":str(first.uploadId)})

func upload_current(room: int,generation: int,room_generation: int) -> bool:
	return generation == session_generation and room_generation == int(game.native_room.generation) and int(game.current_room) == room and game.cms.native.online

func show_item(id: int) -> void:
	var frame = game.objects.get(id)
	var previous := original_photo(str(frame.server_state)) if is_instance_valid(frame) else null
	await show_photo("camera.view",{"itemId":id},"Foto",previous)

func show_thumbnail() -> void:
	var id := int(game.current_room)
	var filename := str(id)+".png"
	var previous := original_texture("thumbnail/"+filename) if id>0 else null
	await show_photo("camera.thumbnail",{},"Miniatura de la sala",previous)

func show_photo(method: String,params: Dictionary,title: String,original: Texture2D=null) -> void:
	var panel: VBoxContainer = game.services.window("camera_view",title,Vector2i(430,450))
	var label: Label = game.services.note(panel,"Cargando imagen…")
	var result: Dictionary = await game.cms.native.request(method,params)
	if not Ui.current(panel):return
	var texture := original if result.get("error")=="camera_photo_not_visible" else photo_texture(result)
	if result.has("error") and texture==null:label.text=reason(result);return
	if texture==null:label.text="La imagen no se pudo abrir.";return
	label.queue_free()
	create_preview(panel).texture=texture

func show_gallery(after := 0) -> void:
	var panel: VBoxContainer = game.services.window("camera_gallery","Galería de fotos",Vector2i(480,465))
	var label: Label = game.services.note(panel,"Cargando fotos…")
	var result: Dictionary = await game.cms.native.request("camera.gallery",{"before":after})
	if not Ui.current(panel):return
	if result.has("error"):label.text=reason(result);return
	if result.photos.is_empty():label.text="Aún no hay fotos publicadas.";return
	label.queue_free()
	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical=Control.SIZE_EXPAND_FILL
	panel.add_child(scroll)
	var rows := VBoxContainer.new()
	rows.size_flags_horizontal=Control.SIZE_EXPAND_FILL
	scroll.add_child(rows)
	for row in result.photos:
		var id := str(row.captureId)
		game.services.button(rows,"%s · Sala %d" % [str(row.username),int(row.room_id)],func():show_photo("camera.view",{"captureId":id},"Foto publicada"))
	if after>0:game.services.button(panel,"Volver al inicio",func():show_gallery())
	if int(result.next)>0:game.services.button(panel,"Más fotos",func():show_gallery(int(result.next)))

static func create_preview(panel: Control) -> TextureRect:
	var image := TextureRect.new()
	image.expand_mode=TextureRect.EXPAND_IGNORE_SIZE
	image.stretch_mode=TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	image.custom_minimum_size=Vector2(210,210)
	image.size_flags_vertical=Control.SIZE_EXPAND_FILL
	panel.add_child(image)
	return image

static func photo_texture(result: Dictionary) -> Texture2D:
	var base64: Variant = result.get("png")
	if not base64 is String or base64.length()>MAX_BYTES*4/3+4:return null
	var image := Image.new()
	if image.load_png_from_buffer(Marshalls.base64_to_raw(base64))!=OK or image.is_empty():return null
	return ImageTexture.create_from_image(image)

func queue_wall(object) -> void:
	var extra := str(object.server_state)
	var source := image_key(extra)
	if source.is_empty():
		var previous := original_photo(extra)
		if previous!=null:object.show_camera_photo(previous)
		return
	if not game.cms.native.online:return
	if wall_textures.has(source):object.show_camera_photo(wall_textures[source]);return
	if queued_walls.size()>=64:return
	queued_walls.append(weakref(object))
	if not loading_walls:call_deferred("load_walls")

func load_walls() -> void:
	if loading_walls:return
	loading_walls=true
	while not queued_walls.is_empty() and game.cms.native.online:
		var reference: WeakRef = queued_walls.pop_front()
		var object = reference.get_ref()
		if not Ui.current(object):continue
		var generation := session_generation
		var source := image_key(str(object.server_state))
		var texture: Texture2D = wall_textures.get(source)
		if texture==null:
			var result: Dictionary = await game.cms.native.request("camera.view",{"itemId":int(object.item_id)})
			if generation!=session_generation:continue
			texture=photo_texture(result)
			if texture!=null:
				wall_textures[source]=texture
				if wall_textures.size()>32:wall_textures.erase(wall_textures.keys()[0])
		if texture!=null and Ui.current(object):object.show_camera_photo(texture)
		await get_tree().create_timer(.09).timeout
	loading_walls=false

static func image_key(data: String) -> String:
	var decoded := photo_metadata(data)
	var url := str(decoded.get("w",""))
	return url if url.begins_with("native-camera/") and url.ends_with(".png") and url.length()==50 else ""

func original_photo(data: String) -> Texture2D:
	var filename := original_name(data)
	return original_texture(filename) if not filename.is_empty() else null

static func original_name(data: String) -> String:
	var decoded := photo_metadata(data)
	var pattern := RegEx.new()
	pattern.compile("^https?://(?:cdm\\.habboworld\\.be|127\\.0\\.0\\.1(?::[0-9]{1,5})?)/assets/camera/([0-9]{1,10}_[0-9]{1,12}\\.png)$")
	var matched := pattern.search(str(decoded.get("w","")))
	return matched.get_string(1) if matched!=null else ""
static func photo_metadata(data: String) -> Dictionary:
	if not data.strip_edges().begins_with("{"):return {}
	var parsed := JSON.new()
	return parsed.data if parsed.parse(data)==OK and parsed.data is Dictionary else {}

func original_texture(filename: String) -> Texture2D:
	if wall_textures.has(filename):return wall_textures[filename]
	var location := Assets.external(ORIGINAL_IMAGES.path_join(filename))
	if not FileAccess.file_exists(location):return null
	var bytes := FileAccess.get_file_as_bytes(location)
	if bytes.size()<33 or bytes.size()>MAX_BYTES or bytes.slice(0,8)!=PackedByteArray([137,80,78,71,13,10,26,10]):return null
	var image := Image.new()
	if image.load_png_from_buffer(bytes)!=OK or image.is_empty():return null
	var texture := ImageTexture.create_from_image(image)
	wall_textures[filename]=texture
	if wall_textures.size()>32:wall_textures.erase(wall_textures.keys()[0])
	return texture

static func reason(result: Dictionary) -> String:
	var code := str(result.get("error",""))
	if code=="camera_publish_wait":return "Espera %d s para volver a publicar." % int(result.get("retryAfter",0))
	if code.contains(" "):return code
	return {
		"camera_disabled":"La cámara está desactivada.",
		"camera_permission":"Tu rango no tiene acceso a la cámara.",
		"camera_insufficient_balance":"Saldo insuficiente.",
		"camera_photo_not_visible":"La foto todavía no está disponible.",
		"camera_capture_not_found":"Captura una foto en esta sala.",
		"camera_thumbnail_owner_required":"Solo el dueño puede guardar la miniatura.",
		"camera_room_session_required":"La sala cambió. Vuelve a abrir la cámara.",
		"database_commit_uncertain":"La confirmación se interrumpió. Repite la misma operación para consultar el recibo."
	}.get(code,"La cámara no pudo completar esta operación.")
