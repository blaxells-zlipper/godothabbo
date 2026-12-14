extends RefCounted
## Each category and its friendship assignment belong to the current account.
const Mysql = preload("res://mysql.gd")
const Text = preload("res://room_text.gd")
const Rules = preload("res://room_catalog.gd")
const METHODS := ["friends.categories.create","friends.categories.rename","friends.categories.delete","friends.categories.assign"]
var social_ref: WeakRef
var social:
	get:return social_ref.get_ref()
var database
func _init(owner):social_ref = weakref(owner);database = owner.database
func abort(error: String) -> Dictionary:
	await database.rollback();return {"error":error}
func execute(uid: int,peer: int,method: String,params: Dictionary) -> Dictionary:
	var name := ""
	if method in ["friends.categories.create","friends.categories.rename"]:
		if not params.get("name") is String:return {"error":"invalid_friend_category_name"}
		name = str(params.name).strip_edges()
		if name.is_empty() or Text.java_length(name)>25 or name.to_utf8_buffer().has(0):return {"error":"invalid_friend_category_name"}
	var category := 0
	if method!="friends.categories.create":
		if not Rules.integer(params.get("categoryId")) or int(params.categoryId)<0:return {"error":"invalid_friend_category"}
		category = int(params.categoryId)
		if category==0 and method!="friends.categories.assign":return {"error":"invalid_friend_category"}
	var target := 0
	if method=="friends.categories.assign":
		if not social.rooms.valid_id(params.get("userId")) or int(params.userId)==uid:return {"error":"invalid_friend"}
		target = int(params.userId)
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var accounts: Dictionary = await social.accounts([uid],true)
	if accounts.has("error"):return await abort(str(accounts.error))
	var error: String = social.account_error(accounts.rows,uid)
	if not error.is_empty():return await abort(error)
	if category>0:
		var found: Dictionary = await database.query("SELECT id FROM messenger_categories WHERE id=%d AND user_id=%d FOR UPDATE" % [category,uid])
		if found.has("error"):return await abort("database_unavailable")
		if found.rows.is_empty():return await abort("friend_category_not_found")
	var result := await mutate(uid,method,name,category,target)
	if result.has("error"):return await abort(str(result.error))
	if social.peer(uid)!=peer:return await abort("native_social_session_required")
	if (await database.commit()).has("error"):
		social.notify_users([uid],"friends.resync")
		return {"error":"database_commit_uncertain"}
	if result.get("changed",false):social.notify_users([uid])
	result.backend = "godot"
	return result

func mutate(uid: int,method: String,name: String,category: int,target: int) -> Dictionary:
	match method:
		"friends.categories.create":
			var saved: Dictionary = await database.query("INSERT INTO messenger_categories(name,user_id) VALUES(%s,%d)" % [Mysql.sql_text(name),uid])
			if saved.has("error") or int(saved.get("insert_id",0))<=0:return {"error":"database_unavailable"}
			return {"changed":true,"categoryId":int(saved.insert_id)}
		"friends.categories.rename":
			return await social.saved("UPDATE messenger_categories SET name=%s WHERE id=%d AND user_id=%d" % [Mysql.sql_text(name),category,uid])
		"friends.categories.delete":
			var cleared: Dictionary = await social.saved("UPDATE messenger_friendships SET category=0 WHERE user_one_id=%d AND category=%d" % [uid,category])
			if cleared.has("error"):return cleared
			return await social.saved("DELETE FROM messenger_categories WHERE id=%d AND user_id=%d" % [category,uid])
		_:
			var friend: Dictionary = await database.query("SELECT id FROM messenger_friendships WHERE user_one_id=%d AND user_two_id=%d LIMIT 1 FOR UPDATE" % [uid,target])
			if friend.has("error"):return {"error":"database_unavailable"}
			if friend.rows.is_empty():return {"error":"friendship_required"}
			return await social.saved("UPDATE messenger_friendships SET category=%d WHERE user_one_id=%d AND user_two_id=%d" % [category,uid,target])
