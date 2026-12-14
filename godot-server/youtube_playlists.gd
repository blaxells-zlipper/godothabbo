extends RefCounted
## Installs the original playlist commands using YouTube's metadata API and
## the original youtube_playlists rows. References are resolved before saving.
const Mysql = preload("res://mysql.gd")
const Numeric = preload("res://clothing_validation.gd")
var commands
var database
var loop: SceneTree
var definitions: Dictionary = {}
var by_item: Dictionary = {}
var fetch_override: Callable

func _init(host: SceneTree,service):
	loop = host;commands = service;database = commands.database
	commands.p10.system_commands.feature_handlers.AddYoutubePlaylistCommand = add
	commands.p10.system_commands.reload_handlers.UpdateYoutubePlaylistsCommand = reload

static func valid_id(value: String) -> bool:
	var rule := RegEx.new();rule.compile("^[A-Za-z0-9_-]{2,64}$")
	return rule.search(value)!=null

func key() -> Dictionary:
	var value: Dictionary = await database.query("SELECT value FROM emulator_settings WHERE `key`='youtube.apikey' LIMIT 1")
	if value.has("error"):return {"error":"database_unavailable"}
	var configured := str(value.rows[0].value).strip_edges() if not value.rows.is_empty() else ""
	if not valid_id(configured):return {"error":"youtube_api_not_configured"}
	return {"key":configured}

func request(path: String,api_key: String) -> Dictionary:
	if fetch_override.is_valid():return await fetch_override.call(path)
	var http := HTTPRequest.new()
	http.timeout = 4.0;http.max_redirects = 0;http.body_size_limit = 1048576
	loop.root.add_child(http)
	var status := http.request("https://www.googleapis.com/youtube/v3/"+path,["X-Goog-Api-Key: "+api_key])
	if status!=OK:http.queue_free();return {"error":"youtube_metadata_unavailable"}
	var response: Array = await http.request_completed
	http.queue_free()
	if int(response[0])!=HTTPRequest.RESULT_SUCCESS or int(response[1])!=200:return {"error":"youtube_metadata_unavailable"}
	var payload: Variant = JSON.parse_string(response[3].get_string_from_utf8())
	return payload if payload is Dictionary and payload.get("items") is Array else {"error":"youtube_metadata_invalid"}

func resolve(id: String,api_key: String) -> Dictionary:
	if not valid_id(id):return {"error":"youtube_playlist_invalid"}
	var header := await request("playlists?part=snippet&id="+id,api_key)
	if header.has("error"):return header
	if header.items.is_empty() or not header.items[0].get("snippet") is Dictionary:return {"error":"youtube_playlist_missing"}
	var head: Dictionary = header.items[0].snippet
	var films: Array = []
	var page := ""
	for _index in range(5):
		var data := await request("playlistItems?part=snippet,contentDetails&maxResults=50&playlistId="+id+("&pageToken="+page.uri_encode() if not page.is_empty() else ""),api_key)
		if data.has("error"):return data
		for entry in data.items:
			if not entry is Dictionary:continue
			var video := str(entry.get("contentDetails",{}).get("videoId",""))
			if video.length()!=11 or not valid_id(video):continue
			var text: Dictionary = entry.get("snippet",{})
			films.append({"id":video,"title":str(text.get("title","")).left(150),"position":int(text.get("position",films.size()))})
		page = str(data.get("nextPageToken",""))
		if page.is_empty():break
	if not page.is_empty():return {"error":"youtube_playlist_pagination_required"}
	return {"id":id,"title":str(head.get("title","")).left(150),"description":str(head.get("description","")).left(512),"videos":films}

func reload(frame: Dictionary,_args: PackedStringArray,_nonce: String) -> Dictionary:
	var rows: Dictionary = await database.query("SELECT item_id,playlist_id FROM youtube_playlists ORDER BY item_id,`order`,playlist_id LIMIT 501")
	if rows.has("error"):return {"error":"database_unavailable"}
	if rows.rows.size()>500:return {"error":"youtube_playlist_pagination_required"}
	var secret := await key() if not rows.rows.is_empty() else {}
	if secret.has("error"):return secret
	var next := {};var mapping := {}
	for row in rows.rows:
		if not commands.p10.current(frame):return {"error":"room_session_required"}
		var id := str(row.playlist_id);var item := int(row.item_id)
		if not next.has(id):
			var playlist := await resolve(id,str(secret.key))
			if playlist.has("error"):return playlist
			next[id] = playlist
		var attached: Array = mapping.get_or_add(item,[])
		if not attached.has(id):attached.append(id)
	if not commands.p10.current(frame):return {"error":"room_session_required"}
	definitions = next;by_item = mapping
	commands.notice(int(frame.peer),await commands.p10.text("commands.succes.cmd_update_youtube_playlists","Listas actualizadas."))
	return {"lists":definitions.size(),"items":by_item.size()}

func add(frame: Dictionary,args: PackedStringArray,_nonce: String) -> Dictionary:
	if args.size()<3 or not valid_id(str(args[2])):return {"error":"youtube_playlist_invalid"}
	var item: Variant = Numeric.integer(args[1])
	if item==null or int(item)<=0:return {"error":"youtube_item_missing"}
	var found: Dictionary = await database.query("SELECT id FROM items_base WHERE id=%d" % int(item))
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.is_empty():return {"error":"youtube_item_missing"}
	var id := str(args[2]);var playlist: Dictionary = definitions.get(id,{})
	if playlist.is_empty():
		var secret := await key()
		if secret.has("error"):return secret
		playlist = await resolve(id,str(secret.key))
	if playlist.has("error"):return playlist
	if not commands.p10.current(frame):return {"error":"room_session_required"}
	var authorised: Dictionary = await commands.p10.permission(frame,"AddYoutubePlaylistCommand")
	if authorised.has("error"):return authorised
	if not commands.p10.current(frame):return {"error":"room_session_required"}
	var existing: Dictionary = await database.query("SELECT 1 FROM youtube_playlists WHERE item_id=%d AND playlist_id=%s LIMIT 1" % [int(item),Mysql.sql_text(id)])
	if existing.has("error"):return {"error":"database_unavailable"}
	if existing.rows.is_empty():
		var added: Dictionary = await database.query("INSERT INTO youtube_playlists(item_id,playlist_id,`order`) SELECT %d,%s,0 FROM items_base WHERE id=%d ON DUPLICATE KEY UPDATE playlist_id=youtube_playlists.playlist_id" % [int(item),Mysql.sql_text(id),int(item)])
		if added.has("error"):return {"error":"database_unavailable"}
	definitions[id] = playlist
	var attached: Array = by_item.get_or_add(int(item),[])
	if not attached.has(id):attached.append(id)
	commands.notice(int(frame.peer),await commands.p10.text("commands.succes.cmd_add_youtube_playlist","Lista añadida."))
	return {"itemId":int(item),"playlistId":id,"videos":playlist.videos.size()}
