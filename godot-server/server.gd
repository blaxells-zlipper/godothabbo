class_name HittyNativeServer
extends SceneTree
## Native authoritative service. Credential/2FA admission is opt-in; existing
## signed tickets retain transition compatibility. Rules execute in Godot.
const Mysql = preload("res://mysql.gd")
const Equipment = preload("res://equipment.gd")
const NativeRooms = preload("res://native_rooms.gd")
const Social = preload("res://social.gd")
const RoomChat = preload("res://room_chat.gd")
const Economy = preload("res://economy.gd")
const Trading = preload("res://trading.gd")
const Authentication = preload("res://authentication.gd")
var authentication
var accounts
var groups
var moderation
var help_services
var commands
var core_reload
var command_batch
var hotel_view
var target_offers
var youtube_playlists
var shutdown_retry_at := 0
var shutdown_draining := false
var progression
var progression_sessions
var room_visits
var profiles
var level_activity
var room_camera
var rewards
var reward_track
var calendar
var polls
var reception
var club
var club_login_pending := {}
var admission
var crafting
var vouchers
var marketplace
var recycler
var wired
var minigames
var trading
var economy
var native_rooms
var social
var respect_refill
var room_chat
var config: Dictionary = {}
var database
var equipment
var listener := TCPServer.new()
var peers: Dictionary = {}
var queue: Array = []
var busy := false
var checking_database := false
var headless_server := false
var fast_polling := false
var next_peer := 0
var work_scheduler = preload("res://work_scheduler.gd").new()
const MAX_RESPONSE := 2*1024*1024
const MAX_CACHE := 4*1024*1024

func _initialize() -> void:
	# Socket I/O yields to this loop. A display frame cap must not add 16 ms
	# to every local database round trip in a multi-query operation.
	headless_server = DisplayServer.get_name() == "headless"
	update_polling(true)
	var path := OS.get_environment("HITTY_CLASSIC_CONFIG")
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--config="): path = arg.trim_prefix("--config=")
	var file := FileAccess.open(path,FileAccess.READ)
	if file == null: push_error("Native server private configuration missing"); quit(1); return
	var parsed = JSON.parse_string(file.get_as_text())
	if not parsed is Dictionary or not parsed.get("database") is Dictionary: push_error("Invalid native server configuration"); quit(1); return
	config = parsed
	database = Mysql.new(self); database.config = config.database
	if "--check-database" in OS.get_cmdline_user_args():
		checking_database = true;call_deferred("check_database_identity");return
	native_rooms = NativeRooms.new(database,[],str(config.get("native_room_scope","main")),bool(config.get("native_room_management",false)))
	native_rooms.original_rooms = true
	native_rooms.effects.enabled = bool(config.get("native_effect_inventory",false))
	native_rooms.companions.transfers.enabled = bool(config.get("native_companion_transfers",false))
	native_rooms.companions.bots.enabled = bool(config.get("native_bot_authority",false))
	native_rooms.companions.plants.enabled = bool(config.get("native_plant_authority",false))
	native_rooms.companions.horse_items.enabled = bool(config.get("native_horse_item_authority",false))
	native_rooms.companions.packages.enabled = bool(config.get("native_pet_package_authority",false))
	native_rooms.lifecycle.enabled = bool(config.get("native_room_lifecycle",false))
	native_rooms.companions.riding.enabled = bool(config.get("native_room_riding_authority",false))
	native_rooms.removal.enabled = bool(config.get("native_room_companion_deletion",false))
	native_rooms.runtime.event.connect(room_event)
	native_rooms.peer_alive = func(id,uid):return peers.has(id) and int(peers[id].uid) == int(uid) and peers[id].socket.get_ready_state() == WebSocketPeer.STATE_OPEN
	social = Social.new(database,native_rooms); social.event.connect(room_event)
	native_rooms.removal.inventory_returned.connect(func(uid,topic,payload):
		var recipient: int = social.peer(uid)
		if recipient > 0:room_event([recipient],topic,payload))
	native_rooms.companions.care.online_peer = func(uid):return social.peer(uid)
	native_rooms.companions.care.awarded.connect(func(uid,award):
		var recipient: int = social.peer(uid)
		if recipient > 0: room_event([recipient],"companions.award",award))
	native_rooms.companions.transfers.inventory_changed.connect(func(uid,pet,removed):
		var recipient: int = social.peer(uid)
		if recipient > 0: room_event([recipient],"companions.inventory",{"userId":uid,"pet":pet,"removed":removed}))
	room_chat = RoomChat.new(database,native_rooms,social); room_chat.event.connect(room_event)
	equipment = Equipment.new(database,self)
	authentication = Authentication.new(database,self,true)
	authentication.peer_alive = func(id):return peers.has(id) and peers[id].socket.get_ready_state() == WebSocketPeer.STATE_OPEN
	accounts = preload("res://accounts.gd").new(authentication,true,config.get("native_smtp",{}))
	respect_refill = preload("res://respect_refill.gd").new(database,native_rooms.scope)
	respect_refill.enabled = bool(config.get("native_respect_refill",false))
	for uid in config.get("native_refill_account_ids",[]):
		if valid_id(uid) and not respect_refill.account_ids.has(int(uid)):respect_refill.account_ids.append(int(uid))
	respect_refill.online_ids = func():return social.sessions.keys()
	respect_refill.replenished.connect(func(uid,balances):
		var recipient: int = social.peer(uid)
		if recipient > 0:room_event([recipient],"companions.respect_refilled",balances))
	economy = Economy.new(database,native_rooms,social,equipment); economy.event.connect(room_event)
	economy.gifts.enabled = bool(config.get("native_gifts_enabled",false))
	economy.item_use.enabled = bool(config.get("native_items_enabled",false))
	economy.clothing.enabled = bool(config.get("native_clothing_enabled",false));economy.clothing.event.connect(room_event)
	native_rooms.special_items.enabled = bool(config.get("native_special_furniture",false))
	native_rooms.transports.enabled = bool(config.get("native_room_transports",false))
	native_rooms.rollers.enabled = bool(config.get("native_room_rollers",false))
	trading = Trading.new(database,native_rooms,social); trading.event.connect(room_event)
	groups = preload("res://groups.gd").new(database,native_rooms,social,bool(config.get("native_groups_enabled",false)))
	groups.event.connect(room_event);native_rooms.groups = groups;native_rooms.catalog.groups = groups
	economy.furnis.groups = groups
	groups.catalog = economy.furnis
	moderation = preload("res://moderation.gd").new(database,native_rooms,social,bool(config.get("native_moderation_enabled",false)))
	wired = preload("res://native_wired.gd").new(moderation,bool(config.get("native_wired_enabled",false)));native_rooms.wired = wired
	wired.runtime_host.private_whisper = room_chat.private_wired_echo
	wired.runtime_host.online_count = func():return social.sessions.size()
	minigames = preload("res://native_minigames.gd").new(moderation,bool(config.get("native_minigames_enabled",false)))
	moderation.event.connect(room_event);moderation.kick_user = moderation_kick;moderation.groups = groups
	authentication.native_ban_revocations = moderation.enabled
	room_chat.moderation = moderation;social.moderation = moderation
	help_services = preload("res://help_services.gd").new(moderation);help_services.event.connect(room_event)
	commands = preload("res://commands.gd").new(moderation);commands.event.connect(room_event);room_chat.commands = commands
	moderation.ticket_whisper = room_chat.private_wired_echo
	room_chat.shadow_bans = commands.plugins.shadow_bans
	social.shadow_bans = commands.plugins.shadow_bans
	room_chat.plugin_social = commands.plugins.social
	native_rooms.plugin_find_furni = commands.plugins.presentation.find_item
	native_rooms.command_adapter = commands.p10
	commands.bank.private_whisper = room_chat.private_wired_echo
	commands.bank.interest.enabled = true
	commands.bank.interest.require_accounts = native_rooms.scope.begins_with("qa_")
	commands.bank.wallet_changed = func(uid):
		var wallet: Dictionary = await economy.wallet(int(uid))
		var peer := int(social.peer(int(uid)))
		if not wallet.has("error") and peer > 0:room_event([peer],"economy.wallet",wallet)
	progression = preload("res://progression.gd").new(moderation,bool(config.get("native_social_extensions_enabled",false)));progression.event.connect(room_event)
	native_rooms.room_games.progression = progression
	native_rooms.music = preload("res://native_room_music.gd").new(native_rooms,social,progression)
	room_camera = preload("res://native_camera.gd").new(moderation,economy,progression)
	room_camera.event.connect(room_event)
	economy.progression = progression
	native_rooms.gym.progression = progression
	native_rooms.football.enabled = bool(config.get("native_football_authority",false))
	progression_sessions = preload("res://progression_sessions.gd").new(progression)
	native_rooms.companions.bots.visitors.previous_online = func(uid,peer):
		var presence: Dictionary = progression_sessions.sessions.get(uid,{})
		return int(presence.get("previousOnline",-1)) if int(presence.get("peer",0))==peer else -1
	room_visits = preload("res://room_visits.gd").new(progression)
	progression_sessions.reconnect_required.connect(func(uid,peer):
		if peers.has(peer) and int(peers[peer].uid) == uid:peers[peer].socket.close(1011,"progression_commit_uncertain"))
	profiles = preload("res://profiles.gd").new(progression)
	commands.plugins.levels.profile_levels = profiles.levels
	commands.plugins.force_name.profiles = profiles
	level_activity = preload("res://profile_level_activity.gd").new(profiles,economy)
	commands.plugins.levels.level_activity = level_activity
	native_rooms.runtime.level_activity = level_activity.track
	native_rooms.runtime.joining.connect(func(room,actor):level_activity.track(int(actor.id),int(actor.peer),"visited",int(room.id)))
	native_rooms.inventory.level_activity = level_activity.track
	room_chat.level_activity = level_activity.track
	room_chat.level_chat_style = level_activity.chat_style
	economy.furnis.stage_level_purchase = level_activity.stage_catalog
	economy.furnis.level_purchase_committed = func(uid,purchase):level_activity.catalog(uid,social.peer(uid),purchase)
	social.extensions = preload("res://social_extensions.gd").new(profiles)
	rewards = preload("res://native_rewards.gd").new(database)
	reward_track = preload("res://reward_track.gd").new(database,rewards)
	wired.runtime_host.account_effects.rewards = rewards
	wired.runtime_host.account_effects.progression = progression
	wired.runtime_host.account_effects.economy = economy
	wired.runtime_host.game_effects.progression = progression
	wired.runtime_host.reward_effects.rewards = rewards
	wired.runtime_host.reward_effects.catalog_reward = preload("res://catalog_delivery.gd").new(database,rewards).stage
	wired.runtime_host.reward_effects.publish_reward = publish_wired_reward
	economy.furnis.rewards = rewards
	rewards.catalog_special.filter_text = profiles.filtered;rewards.catalog_special.awards = progression.awards
	rewards.catalog_special.surfaces.rooms = native_rooms;rewards.catalog_special.surfaces.awards = progression.awards
	economy.item_use.rewards = rewards;economy.item_use.awards = progression.awards;economy.item_use.publish_awards = progression.publish
	economy.gifts.filter_text = profiles.filtered;economy.gifts.awards = progression.awards
	economy.gifts.publish_awards = progression.publish
	calendar = preload("res://calendar_rewards.gd").new(progression,rewards)
	polls = preload("res://polls.gd").new(progression,rewards)
	reception = preload("res://reception.gd").new(progression,rewards)
	club = preload("res://club.gd").new(progression,rewards,bool(config.get("native_club_enabled",false)))
	commands.p10.rewards = rewards;commands.p10.progression = progression;commands.p10.economy = economy
	commands.p10.chat = room_chat;commands.p10.activity = native_rooms.activity;commands.p10.club = club;commands.p10.calendar = calendar
	commands.p10.wallet_changed = commands.bank.wallet_changed
	commands.p10.trading = trading
	core_reload = preload("res://p10_core_reload.gd").new(self)
	command_batch = preload("res://p10_batch.gd").new(commands.p10)
	hotel_view = preload("res://native_hotel_view.gd").new(database,commands,social)
	target_offers = preload("res://target_offers.gd").new(economy,commands)
	youtube_playlists = preload("res://youtube_playlists.gd").new(self,commands)
	commands.p10.shutdown.trading_guard = shutdown_trading
	commands.p10.shutdown.checkpoint = shutdown_checkpoint
	commands.p10.shutdown.finish = shutdown_finish
	club.global_payday_enabled = not native_rooms.scope.begins_with("qa_") and bool(config.get("native_club_global_payday",native_rooms.scope == "main"))
	if club.enabled:rewards.subscription_created = club.created
	admission = preload("res://room_admission.gd").new(moderation,bool(config.get("native_room_admission_enabled",false)))
	crafting = preload("res://crafting.gd").new(progression,rewards,bool(config.get("native_crafting_enabled",false)))
	vouchers = preload("res://vouchers.gd").new(progression,rewards,bool(config.get("native_vouchers_enabled",false)))
	marketplace = preload("res://marketplace.gd").new(progression,rewards,bool(config.get("native_marketplace_enabled",false)))
	recycler = preload("res://recycler.gd").new(progression,rewards,bool(config.get("native_recycler_enabled",false)))
	var game_rules: Dictionary = await native_rooms.room_games.configure()
	if game_rules.has("error"):push_warning("Native room game rules could not be loaded: "+str(game_rules.error))
	var result := listener.listen(int(config.get("port",2110)),"127.0.0.1")
	if result != OK: push_error("Native server port unavailable"); quit(1); return
	print("HITTY_NATIVE_SERVER listening=127.0.0.1:",int(config.get("port",2110))," engine=Godot methods=classic-rooms,native-social,native-chat,native-economy,native-trading,native-authentication")

func check_database_identity() -> void:
	var connected: bool = await database.connect_database(config.database)
	var valid := false
	if connected:
		var probe: Dictionary = await database.query("SELECT DATABASE() AS db,@@port AS port,COUNT(*) AS definitions FROM items_base")
		valid = not probe.has("error") and probe.rows.size() == 1 and str(probe.rows[0].db) == str(config.database.database) and int(probe.rows[0].port) == int(config.database.port) and int(probe.rows[0].definitions) > 0
	print("DATABASE identity_and_definitions=",valid)
	quit(0 if valid else 1)

func publish_wired_reward(uid: int,staged: Dictionary) -> void:
	progression.publish(uid,staged.get("awards",[]))
	if staged.get("wallet",false):await commands.bank.wallet_changed.call(uid)
	var peer := int(social.peer(uid))
	if peer<=0:return
	if not staged.get("items",[]).is_empty() or not staged.get("bots",[]).is_empty() or not staged.get("pets",[]).is_empty():room_event([peer],"inventory.changed",{"userId":uid})
	if not staged.get("effects",[]).is_empty():room_event([peer],"effects.inventory_changed",{"userId":uid})
	for badge in staged.get("badges",[]):room_event([peer],"profile.badges.changed",{"userId":uid,"badge":badge})

func room_event(recipients: Array, topic: String, payload: Dictionary) -> void:
	if social != null:
		if topic == "rooms.joined" and int(payload.unit.get("type",1)) == 1: social.changed_presence(int(payload.unit.id))
		if topic == "rooms.left" and int(payload.userId) > 0: social.changed_presence(int(payload.userId))
	var encoded := JSON.stringify({"event":topic,"data":payload})
	for id in recipients:
		if peers.has(id) and peers[id].socket.get_ready_state() == WebSocketPeer.STATE_OPEN:
			peers[id].socket.send_text(encoded)
			if topic == "rooms.replaced": peers[id].socket.close(1008,"room_session_replaced")
			if topic == "moderation.disconnect":peers[id].socket.close(1008,str(payload.reason))

func moderation_kick(uid: int) -> void:
	var peer: int = social.peer(uid)
	if peer <= 0:return
	var member: Dictionary = native_rooms.runtime.membership.get(uid,{})
	if native_rooms.runtime.rooms.has(int(member.get("room",0))):native_rooms.runtime.emit_to(int(member.room),peer,"rooms.kicked",{"reason":"moderation"})
	await native_rooms.execute(uid,peer,"rooms.leave",{})

func _process(_delta: float) -> bool:
	if not listener.is_listening():return false
	native_rooms.companions.riding.poll_pending(Time.get_ticks_msec()/1000.0)
	native_rooms.runtime.tick(Time.get_ticks_msec()/1000.0)
	native_rooms.effects.poll(Time.get_ticks_msec())
	if wired != null and wired.enabled:wired.runtime_host.poll(Time.get_ticks_msec())
	if commands != null:commands.quick.tick()
	if listener.is_connection_available():
		var tcp := listener.take_connection()
		tcp.set_no_delay(true)
		if peers.size() >= 128: tcp.disconnect_from_host()
		else:
			next_peer += 1
			var socket := WebSocketPeer.new()
			socket.inbound_buffer_size = 65536; socket.outbound_buffer_size = MAX_RESPONSE; socket.max_queued_packets = 64
			socket.accept_stream(tcp)
			peers[next_peer] = {"socket":socket,"uid":0,"address":tcp.get_connected_host(),"native_login":false,"opened":Time.get_unix_time_from_system(),"cache":{},"cache_bytes":0,"inflight":{},"last_id":0,"window":0,"count":0}
	var now := Time.get_unix_time_from_system()
	for id in peers.keys():
		var peer: Dictionary = peers[id]; var socket: WebSocketPeer = peer.socket
		socket.poll()
		if socket.get_ready_state() == WebSocketPeer.STATE_CLOSED:
			native_rooms.effects.peer_closed(int(peer.uid),int(id))
			admission.peer_closed(int(peer.uid),int(id))
			progression_sessions.peer_closed(int(peer.uid),int(id))
			profiles.peer_closed(int(peer.uid),int(id))
			level_activity.closed(int(peer.uid),int(id))
			room_camera.peer_closed(int(peer.uid),int(id))
			native_rooms.dice.clear_rig(int(peer.uid),int(id))
			help_services.peer_closed(int(peer.uid),int(id));native_rooms.runtime.peer_closed(int(id)); social.peer_closed(int(peer.uid),int(id)); room_chat.peer_closed(int(peer.uid),int(id)); trading.peer_closed(int(peer.uid),int(id)); authentication.peer_closed(int(id)); accounts.peer_closed(int(id)); peers.erase(id); continue
		if int(peer.uid) == 0 and now-float(peer.opened) > 10 and not authentication.has_admission_grace(int(id)) and not accounts.has_grace(int(id)): socket.close(1008,"authentication_timeout")
		if socket.get_ready_state() != WebSocketPeer.STATE_OPEN: continue
		for n in range(mini(16,socket.get_available_packet_count())):
			var bytes := socket.get_packet()
			if bytes.size() > 8192 or not socket.was_string_packet(): socket.close(1008,"invalid_message"); break
			var request = JSON.parse_string(bytes.get_string_from_utf8())
			if not request is Dictionary or not valid_id(request.get("id")) or not request.get("method") is String:
				socket.close(1008,"invalid_request"); break
			if int(peer.window) != int(now): peer.window = int(now); peer.count = 0
			peer.count += 1
			if peer.count > 30 or queue.size() >= 256: reply(peer,int(request.id),{"error":"rate_limited"}); continue
			if peer.cache.has(int(request.id)): socket.send_text(peer.cache[int(request.id)]); continue
			if peer.inflight.has(int(request.id)): continue
			if int(request.id) <= int(peer.last_id): reply(peer,int(request.id),{"error":"stale_request_id"}); continue
			peer.last_id = int(request.id)
			if int(peer.uid) == 0:
				if request.method not in ["auth.login","auth.two-factor","auth.status","auth.register","auth.recover.request","auth.recover.complete"]: reply(peer,int(request.id),{"error":"authentication_required"}); continue
				peer.opened = now
			peer.inflight[int(request.id)] = true; queue.append({"peer":id,"request":request,"received_ms":Time.get_ticks_msec()})
	if not busy:schedule_work()
	social.flush_presence()
	update_polling(busy or not queue.is_empty())
	return false

func update_polling(active: bool) -> void:
	if not headless_server or active == fast_polling:return
	fast_polling = active
	# Headless windows cannot draw, so OS::add_frame_delay applies this sleep
	# even with low_processor_usage_mode=false. A max_fps change alone does
	# not remove the default 6.9 ms delay from every awaited SQL round trip.
	OS.low_processor_usage_mode_sleep_usec = 1000 if active else 6900
	Engine.max_fps = 1000 if active else 240

func schedule_work() -> void:
	var now := Time.get_ticks_msec()
	if commands.p10.shutdown.due() and now>=shutdown_retry_at:
		resolve_shutdown();return
	if shutdown_draining:return
	var ready := [moderation.automatic_due(),room_visits.needs_work(),wired.runtime_host.needs_work(now),progression_sessions.needs_work(),respect_refill.needs_work(now),trading.pending_cleanup(),not native_rooms.activity.pending.is_empty(),native_rooms.dice.needs_work(now),native_rooms.signs.needs_work(now),native_rooms.companions.simulation.feeding.needs_work(now),native_rooms.companions.care.needs_work(now),native_rooms.companions.simulation.toys.needs_work(now),native_rooms.companions.simulation.needs_work(now/1000.0),native_rooms.lifecycle.needs_work(now/1000.0),commands.bank.interest.needs_work(now),native_rooms.walk_effects.needs_work(),native_rooms.gym.needs_work(),native_rooms.switches.needs_work(),native_rooms.football.needs_work(now),native_rooms.pirate.needs_work(now),economy.gifts.needs_work(now),club.enabled and (not club_login_pending.is_empty() or club.automatic_due()),native_rooms.special_items.needs_work(now),native_rooms.transports.needs_work(now),native_rooms.rollers.needs_work(now)]
	ready.append(level_activity.needs_work())
	ready.append(native_rooms.room_games.needs_work())
	match work_scheduler.select(ready,not queue.is_empty()):
		-1:dispatch(queue.pop_front())
		0:resolve_moderation()
		1:record_native_visits()
		2:resolve_native_wired()
		3:update_native_progression()
		4:refill_native_respects()
		5:cleanup_trades()
		6:cleanup_idle()
		7:resolve_native_dice()
		8:resolve_native_votes()
		9:resolve_pet_feeding()
		10:resolve_pet_care()
		11:resolve_pet_toys()
		12:checkpoint_pets()
		13:unload_native_room()
		14:resolve_bank_interest()
		15:resolve_walk_clothing()
		16:resolve_gym_progress()
		17:resolve_switch_approach()
		18:resolve_football()
		19:resolve_pirate()
		20:resolve_gifts()
		21:resolve_club()
		22:resolve_special_furniture()
		23:resolve_room_transports()
		24:resolve_room_rollers()
		25:resolve_level_activity()
		26:resolve_room_games()

func resolve_level_activity() -> void:
	busy = true;await level_activity.step();busy = false
func resolve_room_games() -> void:
	busy = true;await native_rooms.room_games.step();busy = false

func shutdown_trading(suspended: bool) -> Dictionary:
	trading.suspended = suspended
	return {"suspended":suspended}

func resolve_shutdown() -> void:
	busy = true
	var result: Dictionary = await commands.p10.shutdown.step()
	if result.has("error"):
		shutdown_retry_at = Time.get_ticks_msec()+2000
		print("NATIVE_SHUTDOWN_CHECKPOINT_RETRY ",result.error)
	busy = false

func shutdown_checkpoint() -> Dictionary:
	shutdown_draining = true
	for entry in trading.active.values():
		var cancelled: Dictionary = await trading.cancel(entry,"server_shutdown")
		if cancelled.has("error"):return cancelled
	for id in peers.keys():
		var uid := int(peers.get(id,{}).get("uid",0))
		if uid<=0:continue
		var result := {}
		if int(native_rooms.runtime.membership.get(uid,{}).get("peer",0))==int(id):
			result = await native_rooms.execute(uid,int(id),"rooms.leave",{})
		if result.has("error"):return result
	return {"trades":true,"rooms":true}

func shutdown_finish() -> Dictionary:
	listener.stop()
	for peer in peers.values():
		peer.socket.close(1001,"server_shutdown")
		peer.socket.poll()
	quit(0)
	return {"stopping":true}

func resolve_gifts() -> void:
	busy = true
	await economy.gifts.step(Time.get_ticks_msec())
	busy = false
func resolve_club() -> void:
	busy = true
	if not club_login_pending.is_empty():
		var uid := int(club_login_pending.keys()[0]);var peer := int(club_login_pending[uid]);club_login_pending.erase(uid)
		if social.peer(uid) == peer:await club.execute(uid,peer,"club.claim_payday",{})
	else:await club.automatic()
	busy = false
func resolve_special_furniture() -> void:
	busy = true
	await native_rooms.special_items.tick(Time.get_ticks_msec())
	busy = false
func resolve_room_transports() -> void:
	busy = true
	await native_rooms.transports.tick(Time.get_ticks_msec())
	busy = false
func resolve_room_rollers() -> void:
	busy = true
	await native_rooms.rollers.tick(Time.get_ticks_msec())
	busy = false

func resolve_pirate() -> void:
	busy = true
	await native_rooms.pirate.step(Time.get_ticks_msec())
	busy = false

func resolve_football() -> void:
	busy = true
	var result: Dictionary = await native_rooms.football.step(Time.get_ticks_msec())
	if result.has("error"):push_warning("Native football: "+str(result.error))
	busy = false

func resolve_switch_approach() -> void:
	busy = true
	await native_rooms.switches.step()
	busy = false

func resolve_gym_progress() -> void:
	busy = true
	var result: Dictionary = await native_rooms.gym.step()
	if result.has("error"):push_warning("Native gym progress: "+str(result.error))
	busy = false

func resolve_walk_clothing() -> void:
	busy = true
	var result: Dictionary = await native_rooms.walk_effects.step()
	if result.has("error"):push_warning("Native walk clothing: "+str(result.error))
	busy = false

func resolve_bank_interest() -> void:
	busy = true
	var result: Dictionary = await commands.bank.interest.step(Time.get_ticks_msec())
	if result.has("error"):push_warning("Native bank interest: "+str(result.error))
	busy = false

func update_native_progression() -> void:
	busy = true
	await progression_sessions.step()
	busy = false

func record_native_visits() -> void:
	busy = true;await room_visits.step();busy = false

func resolve_native_wired() -> void:
	busy = true;await wired.runtime_host.step(Time.get_ticks_msec());busy = false

func resolve_pet_feeding() -> void:
	busy = true
	await native_rooms.companions.simulation.feeding.step(Time.get_ticks_msec())
	busy = false

func refill_native_respects() -> void:
	busy = true
	await respect_refill.step(Time.get_ticks_msec())
	busy = false

func resolve_pet_toys() -> void:
	busy = true
	await native_rooms.companions.simulation.toys.step(Time.get_ticks_msec())
	busy = false

func checkpoint_pets() -> void:
	busy = true
	await native_rooms.companions.simulation.step(Time.get_ticks_msec()/1000.0)
	busy = false

func unload_native_room() -> void:
	busy = true
	await native_rooms.lifecycle.step(Time.get_ticks_msec()/1000.0)
	busy = false

func resolve_pet_care() -> void:
	busy = true
	await native_rooms.companions.care.step(Time.get_ticks_msec())
	busy = false

func cleanup_trades() -> void:
	busy = true; await trading.cleanup(); busy = false

func resolve_native_dice() -> void:
	busy = true; await native_rooms.dice.step(Time.get_ticks_msec()); busy = false

func resolve_native_votes() -> void:
	busy = true; await native_rooms.signs.recover(Time.get_ticks_msec()); busy = false

func cleanup_idle() -> void:
	var expired: Dictionary = native_rooms.activity.next_expiry()
	if expired.is_empty(): return
	busy = true
	var uid := int(expired.uid); var peer := int(expired.peer); var room := int(expired.room.id)
	native_rooms.runtime.emit_to(room,peer,"rooms.kicked",{"reason":"idle"})
	native_rooms.runtime.leave(uid,peer)
	# Hotel view retains the authenticated messenger session and its watchers.
	# rooms.left already marks presence dirty (online, but no longer in-room).
	busy = false

static func valid_id(value: Variant) -> bool:
	return (value is int or value is float) and is_finite(float(value)) and float(value) == floorf(float(value)) and float(value) > 0 and float(value) < 2147483647

func reply(peer: Dictionary, id: int, result: Dictionary) -> void:
	var encoded := JSON.stringify({"id":id,"result":result})
	var size := encoded.to_utf8_buffer().size()
	if size>1500000 and size<=NativeRooms.MAX_SNAPSHOT_BYTES and int(peer.get("uid",0))>0:
		# Dense room snapshots repeat the same original furniture fields.
		# Keep the existing WebSocket cap and bound the expanded result too.
		var raw := JSON.stringify(result).to_utf8_buffer()
		encoded = JSON.stringify({"id":id,"encoding":"gzip","bytes":raw.size(),"payload":Marshalls.raw_to_base64(raw.compress(FileAccess.COMPRESSION_GZIP))})
	if encoded.to_utf8_buffer().size() > MAX_RESPONSE:encoded = JSON.stringify({"id":id,"result":{"error":"response_too_large"}})
	if peer.cache.has(id): peer.cache_bytes -= str(peer.cache[id]).to_utf8_buffer().size()
	peer.cache[id] = encoded
	peer.cache_bytes += encoded.to_utf8_buffer().size()
	peer.inflight.erase(id)
	while peer.cache.size() > 256 or int(peer.cache_bytes) > MAX_CACHE:
		var oldest = peer.cache.keys()[0]; peer.cache_bytes -= str(peer.cache[oldest]).to_utf8_buffer().size(); peer.cache.erase(oldest)
	if peer.socket.get_ready_state() == WebSocketPeer.STATE_OPEN: peer.socket.send_text(encoded)

func dispatch(entry: Dictionary) -> void:
	busy = true
	var dispatch_started := Time.get_ticks_msec()
	if not peers.has(entry.peer): busy = false; return
	var peer: Dictionary = peers[entry.peer]; var request: Dictionary = entry.request
	var id := int(request.id)
	if peer.cache.has(id): peer.socket.send_text(peer.cache[id]); busy = false; return
	if str(request.method).begins_with("auth."):
		if request.method == "auth.login" and int(peer.uid) > 0:
			if request.get("params") is Dictionary: request.params.erase("password")
			reply(peer,id,{"error":"already_authenticated"}); busy = false; return
		var result: Dictionary
		if not request.get("params",{}) is Dictionary:result = {"error":"invalid_parameters"}
		elif request.method in ["auth.register","auth.recover.request","auth.recover.complete"]:result = await accounts.execute(int(entry.peer),str(request.method),request.get("params",{}),str(peer.address))
		else:result = await authentication.execute(int(entry.peer),str(request.method),request.get("params",{}),str(peer.address))
		if result.has("error"):print("NATIVE_AUTH rejected=",str(result.error))
		if result.get("authenticated",false) or result.get("requires2fa",false):
			var owner := int(authentication.sessions.get(int(entry.peer),{}).get("uid",0))
			for other in peers:
				if int(other) != int(entry.peer) and owner > 0 and int(peers[other].uid) == owner: peers[other].socket.close(1008,"session_replaced")
		if result.get("authenticated",false) and peers.has(entry.peer) and peer.socket.get_ready_state() == WebSocketPeer.STATE_OPEN:
			if int(trading.session_peers.get(int(result.userId),0)) != int(entry.peer): trading.authenticated(int(result.userId),int(entry.peer))
			peer.uid = int(result.userId); peer.native_login = true
			social.activate(int(peer.uid),int(entry.peer))
			if club.enabled:club_login_pending[int(peer.uid)] = int(entry.peer)
			if progression.enabled:
				var initialized: Dictionary = await progression_sessions.login(int(peer.uid),int(entry.peer))
				if initialized.has("error"):
					push_warning("Native login progression failed: "+str(initialized.error))
					reply(peer,id,{"error":"login_progression_unavailable"});peer.socket.close(1011,"login_progression_unavailable");busy = false;return
			await level_activity.login(int(peer.uid),int(entry.peer))
		reply(peer,id,result); busy = false; return
	if str(request.method).begins_with("account."):
		var result: Dictionary = await accounts.execute(int(entry.peer),str(request.method),request.get("params",{}),str(peer.address)) if peer.native_login and request.get("params",{}) is Dictionary else {"error":"authentication_required"}
		reply(peer,id,result)
		if result.get("sessionEnded",false):
			# Let the committed receipt leave the WebSocket before the close
			# handshake. Admission has already been revoked in SQL and memory.
			create_timer(.2).timeout.connect(func():
				if peers.has(entry.peer):peers[entry.peer].socket.close(1000,"account_session_ended"))
		busy = false;return
	if peer.native_login:
		var valid: Dictionary = await authentication.validate(int(entry.peer))
		if valid.has("error"):
			reply(peer,id,valid)
			if str(valid.error) != "database_unavailable": peer.socket.close(1008,"native_session_invalid")
			busy = false; return
	if not await trading.recover(): reply(peer,id,{"error":"database_unavailable"}); busy = false; return
	if str(request.method).begins_with("rooms."):
		var configured: Dictionary = await native_rooms.activity.configure()
		if configured.has("error"): reply(peer,id,configured); busy = false; return
	var result: Dictionary
	if str(request.method).begins_with("rooms."):
		var method: String = str(request.method); var params: Variant = request.get("params",{})
		if not params is Dictionary: result = {"error":"invalid_parameters"}
		else: result = await native_rooms.execute(int(peer.uid),int(entry.peer),method,params)
		if request.method == "rooms.open" and result.get("backend") == "godot": social.activate(int(peer.uid),int(entry.peer)); room_chat.activate(int(peer.uid),int(entry.peer))
	elif request.method == "chat.send":
		result = await room_chat.execute(int(peer.uid),int(entry.peer),request.get("params",{})) if request.get("params",{}) is Dictionary else {"error":"invalid_parameters"}
	elif request.method == "commands.multi.run":
		result = await command_batch.run(int(peer.uid),int(entry.peer),request.get("params",{})) if request.get("params",{}) is Dictionary else {"error":"invalid_parameters"}
	elif request.method == "hotelview.state":
		result = await hotel_view.state(int(peer.uid),int(entry.peer))
	elif str(request.method).begins_with("friends."):
		result = await social.execute(int(peer.uid),int(entry.peer),str(request.method),request.get("params",{})) if request.get("params",{}) is Dictionary else {"error":"invalid_parameters"}
	elif str(request.method).begins_with("effects."):
		result = await native_rooms.effects.execute(int(peer.uid),int(entry.peer),str(request.method),request.get("params",{})) if request.get("params",{}) is Dictionary else {"error":"invalid_parameters"}
	elif str(request.method).begins_with("camera."):
		result = await room_camera.execute(int(peer.uid),int(entry.peer),str(request.method),request.get("params",{})) if request.get("params",{}) is Dictionary else {"error":"invalid_parameters"}
	elif request.method == "economy.bank.receipt":
		result = await commands.bank.receipt(int(peer.uid),int(entry.peer),request.get("params",{})) if request.get("params",{}) is Dictionary else {"error":"invalid_parameters"}
	elif request.method == "economy.target.state":
		result = await target_offers.state(int(peer.uid),int(entry.peer))
	elif request.method == "economy.target.buy":
		result = await target_offers.buy(int(peer.uid),int(entry.peer),request.get("params",{})) if request.get("params",{}) is Dictionary else {"error":"invalid_parameters"}
	elif str(request.method).begins_with("economy."):
		result = await economy.execute(int(peer.uid),int(entry.peer),str(request.method),request.get("params",{})) if request.get("params",{}) is Dictionary else {"error":"invalid_parameters"}
	elif str(request.method).begins_with("trade."):
		result = await trading.execute(int(peer.uid),int(entry.peer),str(request.method),request.get("params",{})) if request.get("params",{}) is Dictionary else {"error":"invalid_parameters"}
	elif str(request.method).begins_with("groups."):
		result = await groups.execute(int(peer.uid),int(entry.peer),str(request.method),request.get("params",{})) if request.get("params",{}) is Dictionary else {"error":"invalid_parameters"}
	elif str(request.method).begins_with("moderation."):
		result = await moderation.execute(int(peer.uid),int(entry.peer),str(request.method),request.get("params",{})) if request.get("params",{}) is Dictionary else {"error":"invalid_parameters"}
	elif str(request.method).begins_with("guides.") or str(request.method).begins_with("guardians."):
		result = await help_services.execute(int(peer.uid),int(entry.peer),str(request.method),request.get("params",{})) if request.get("params",{}) is Dictionary else {"error":"invalid_parameters"}
	elif str(request.method).begins_with("achievements.") or str(request.method).begins_with("talents.") or str(request.method) in ["profile.safety_quiz","profile.activity"]:
		result = await progression.execute(int(peer.uid),int(entry.peer),str(request.method),request.get("params",{})) if request.get("params",{}) is Dictionary else {"error":"invalid_parameters"}
	elif request.method == "reward_track.state":
		result = await reward_track.state(int(peer.uid))
	elif request.method in ["reward_track.claim","reward_track.buy_premium"]:
		var params: Variant = request.get("params",{})
		result = await reward_track.change(int(peer.uid),str(request.method),params) if params is Dictionary else {"error":"invalid_parameters"}
		if result.get("granted",false):
			room_event([entry.peer],"profile.badges.changed",{"userId":int(peer.uid),"badge":result.badge})
		if result.get("walletChanged",false):await commands.bank.wallet_changed.call(int(peer.uid))
	elif str(request.method).begins_with("calendar."):
		result = await calendar.execute(int(peer.uid),int(entry.peer),str(request.method),request.get("params",{})) if request.get("params",{}) is Dictionary else {"error":"invalid_parameters"}
	elif str(request.method).begins_with("polls."):
		result = await polls.execute(int(peer.uid),int(entry.peer),str(request.method),request.get("params",{})) if request.get("params",{}) is Dictionary else {"error":"invalid_parameters"}
	elif str(request.method).begins_with("reception."):
		result = await reception.execute(int(peer.uid),int(entry.peer),str(request.method),request.get("params",{})) if request.get("params",{}) is Dictionary else {"error":"invalid_parameters"}
	elif str(request.method).begins_with("club."):
		result = await club.execute(int(peer.uid),int(entry.peer),str(request.method),request.get("params",{})) if request.get("params",{}) is Dictionary else {"error":"invalid_parameters"}
	elif str(request.method).begins_with("admission."):
		result = await admission.execute(int(peer.uid),int(entry.peer),str(request.method),request.get("params",{})) if request.get("params",{}) is Dictionary else {"error":"invalid_parameters"}
	elif str(request.method).begins_with("crafting."):
		result = await crafting.execute(int(peer.uid),int(entry.peer),str(request.method),request.get("params",{})) if request.get("params",{}) is Dictionary else {"error":"invalid_parameters"}
	elif str(request.method).begins_with("vouchers."):
		result = await vouchers.execute(int(peer.uid),int(entry.peer),str(request.method),request.get("params",{})) if request.get("params",{}) is Dictionary else {"error":"invalid_parameters"}
	elif str(request.method).begins_with("marketplace."):
		result = await marketplace.execute(int(peer.uid),int(entry.peer),str(request.method),request.get("params",{})) if request.get("params",{}) is Dictionary else {"error":"invalid_parameters"}
	elif str(request.method).begins_with("recycler."):
		result = await recycler.execute(int(peer.uid),int(entry.peer),str(request.method),request.get("params",{})) if request.get("params",{}) is Dictionary else {"error":"invalid_parameters"}
	elif str(request.method).begins_with("wired."):
		result = await wired.execute(int(peer.uid),int(entry.peer),str(request.method),request.get("params",{})) if request.get("params",{}) is Dictionary else {"error":"invalid_parameters"}
	elif str(request.method).begins_with("games."):
		result = await minigames.execute(int(peer.uid),int(entry.peer),str(request.method),request.get("params",{})) if request.get("params",{}) is Dictionary else {"error":"invalid_parameters"}
	elif str(request.method).begins_with("profile."):
		result = await profiles.execute(int(peer.uid),int(entry.peer),str(request.method),request.get("params",{})) if request.get("params",{}) is Dictionary else {"error":"invalid_parameters"}
	else: result = {"error":"unknown_method"}
	if not result.has("error"):
		var method := str(request.method)
		if request.get("params",{}) is Dictionary:
			await advance_reward_track(int(peer.uid),method,request.get("params",{}),result)
		if method in ["groups.join","groups.create"] or method == "economy.catalog.buy" and result.get("purchase",{}).has("subscription"):
			native_rooms.transports.invalidate_access(int(peer.uid))
		elif method in ["groups.accept","groups.remove","groups.delete"]:
			native_rooms.transports.invalidate_access(0 if method == "groups.delete" else int(request.get("params",{}).get("userId",peer.uid)))
	if result.has("error") and native_rooms.scope.begins_with("qa_"):print("NATIVE_QA_REJECT method=",str(request.method)," error=",str(result.error))
	reply(peer,id,result); busy = false
	var elapsed := Time.get_ticks_msec()-dispatch_started
	var queued_ms := dispatch_started-int(entry.get("received_ms",dispatch_started))
	if elapsed > 1000 or queued_ms > 1000:print("NATIVE_REQUEST_TIMING method=",request.method," queued_ms=",queued_ms," execution_ms=",elapsed)

func resolve_moderation() -> void:
	busy = true;await moderation.automatic();await help_services.tick();busy = false



func advance_reward_track(uid: int, method: String, params: Dictionary, result: Dictionary) -> void:
	if result.get("unchanged",false) or result.get("replayed",false) or result.get("pending",false):return
	var action := str(reward_track.ACTIVITIES.get(method,""))
	match method:
		"rooms.open":
			if result.has("selfId") and int(result.get("ownerId",uid)) != uid:action = "enter_other_users_room"
		"rooms.move":
			if result.has("itemId"):action = "move_item"
		"rooms.dance":
			if int(result.get("dance",0)) > 0:action = "dance"
		"rooms.action":
			if int(result.get("action",0)) == 1:action = "wave"
		"economy.catalog.buy":
			if not result.get("purchase",{}).get("items",[]).is_empty():action = "buy_from_catalogue"
		"friends.relation":
			if int(params.get("relation",0)) > 0:action = "set_relationship_status"
		"profile.badges.wear":
			if not result.get("badges",[]).is_empty():action = "wear_badge"
		"chat.send":
			if result.get("delivered",false) and not result.get("command",false):
				var member: Dictionary = native_rooms.runtime.membership.get(uid,{})
				var room: Dictionary = native_rooms.runtime.rooms.get(int(member.get("room",0)),{})
				if room.get("actors",{}).values().filter(func(actor):return int(actor.get("unit_type",1)) == 1).size() > 1:action = "chat_with_someone"
	if not action.is_empty():await reward_track.advance(uid,action)
