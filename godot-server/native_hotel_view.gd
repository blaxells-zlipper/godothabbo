extends RefCounted
## Installed post-entry news and Hall of Fame. The leaderboard uses the
## canonical local query shape, with a single server-owned SQL projection.
var database
var commands
var social
var snapshot: Dictionary = {}

func _init(connection,command_service,messenger):
	database = connection;commands = command_service;social = messenger
	commands.p10.system_commands.reload_handlers.UpdateHotelViewCommand = reload

func read() -> Dictionary:
	var standings: Dictionary = await database.query("SELECT u.id,u.username,u.look,MAX(s.hof_points) AS hof_points FROM users_settings s JOIN users u ON u.id=s.user_id WHERE s.hof_points>0 GROUP BY u.id,u.username,u.look ORDER BY hof_points DESC,u.id ASC LIMIT 10")
	var news: Dictionary = await database.query("SELECT id,title,text,image,button_text,button_type,button_link FROM hotelview_news ORDER BY id DESC LIMIT 10")
	if standings.has("error") or news.has("error"):return {"error":"database_unavailable"}
	var winners: Array = []
	for row in standings.rows:
		var id := int(row.id)
		winners.append({"userId":id,"name":str(row.username),"figure":str(row.look),"rank":winners.size()+1,"points":int(row.hof_points)})
	return {"backend":"godot","competition":"xmasRoomComp","winners":winners,"news":news.rows}

func reload(frame: Dictionary,_args: PackedStringArray,_key: String) -> Dictionary:
	if not commands.p10.current(frame):return {"error":"room_session_required"}
	var view := await read()
	if view.has("error"):return view
	snapshot = view
	var peers: Array = []
	for uid in social.sessions:
		var peer := int(social.peer(int(uid)))
		if peer>0:peers.append(peer)
	commands.event.emit(peers,"hotelview.changed",snapshot)
	commands.notice(int(frame.peer),await commands.p10.text("commands.succes.cmd_update_hotel_view","Vista del hotel actualizada."))
	return {"updated":true,"winners":view.winners.size(),"news":view.news.size()}

func state(uid: int,peer: int) -> Dictionary:
	if social.peer(uid)!=peer:return {"error":"hotelview_session_required"}
	if snapshot.is_empty():
		var view := await read()
		if view.has("error"):return view
		snapshot = view
	return snapshot.duplicate(true)
