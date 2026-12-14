extends RefCounted
## Original altar/recipe/ingredient definitions. The complete inventory exchange,
## discovery, limited stock, achievements and immutable receipt commit together.
const Mysql = preload("res://mysql.gd")
const Rules = preload("res://room_catalog.gd")
const Receipts = preload("res://native_receipts.gd")
var progression;var moderation;var database;var social;var rooms;var rewards;var receipts
var enabled := false
func _init(authority,grants,active := false):progression = authority;moderation = authority.moderation;database = authority.database;social = authority.social;rooms = authority.rooms;rewards = grants;receipts = Receipts.new(database);enabled = active
func context(uid: int,peer: int,altar: int,lock := false) -> Dictionary:
	var member: Dictionary = rooms.runtime.membership.get(uid,{})
	if int(member.get("peer",0)) != peer:return {"error":"room_session_required"}
	var item: Dictionary = await database.query("SELECT i.id,i.item_id,i.room_id FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.id=%d AND i.room_id=%d%s" % [altar,int(member.room)," FOR UPDATE OF i" if lock else ""])
	if item.has("error"):return {"error":"database_unavailable"}
	if item.rows.is_empty():return {"error":"crafting_altar_not_in_room"}
	return {"roomId":int(member.room),"altarId":altar,"baseId":int(item.rows[0].item_id)}
func definitions(base_id: int) -> Dictionary:
	var found: Dictionary = await database.query("SELECT r.id,r.product_name,r.reward,r.achievement,r.secret,r.limited,r.remaining FROM crafting_recipes r JOIN crafting_altars_recipes a ON a.recipe_id=r.id WHERE a.altar_id=%d AND r.enabled='1' ORDER BY r.id" % base_id)
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.is_empty():return {"error":"crafting_altar_unavailable"}
	var ids: Array[String] = [];var recipes := {};var ingredients := {}
	for row in found.rows:ids.append(str(int(row.id)));row.ingredients = {};recipes[int(row.id)] = row
	var parts: Dictionary = await database.query("SELECT recipe_id,item_id,amount FROM crafting_recipes_ingredients WHERE recipe_id IN (%s) ORDER BY recipe_id,item_id" % ",".join(ids))
	if parts.has("error"):return {"error":"database_unavailable"}
	for row in parts.rows:
		var recipe: Dictionary = recipes[int(row.recipe_id)]
		if int(row.amount) <= 0 or int(row.amount) > 1000 or recipe.ingredients.has(int(row.item_id)):return {"error":"invalid_crafting_configuration"}
		recipe.ingredients[int(row.item_id)] = int(row.amount);ingredients[int(row.item_id)] = true
	for row in found.rows:
		if row.ingredients.is_empty():return {"error":"invalid_crafting_configuration"}
	var required: Dictionary = ingredients.duplicate()
	for row in found.rows:required[int(row.reward)] = true
	var keys: Array[String] = []
	for id in required:keys.append(str(int(id)))
	var bases: Dictionary = await database.query("SELECT id FROM items_base WHERE id IN (%s)" % ",".join(keys))
	if bases.has("error"):return {"error":"database_unavailable"}
	var present := {}
	for row in bases.rows:present[int(row.id)] = true
	for row in found.rows:
		row.available = present.has(int(row.reward));row.missingDefinitions = []
		if not row.available:row.missingDefinitions.append(int(row.reward))
		for id in row.ingredients:
			if not present.has(int(id)):row.available = false;row.missingDefinitions.append(int(id))
	return {"recipes":found.rows,"ingredients":ingredients.keys()}
static func matches(recipe: Dictionary,counts: Dictionary,exact := true) -> bool:
	if exact and recipe.ingredients.size() != counts.size():return false
	for id in recipe.ingredients:
		if int(counts.get(int(id),0)) != int(recipe.ingredients[id]):return false
	return true
static func possible(recipe: Dictionary,counts: Dictionary) -> bool:
	if not recipe.get("available",true):return false
	if str(recipe.limited) == "1" and int(recipe.remaining) <= 0:return false
	for id in counts:
		if not recipe.ingredients.has(int(id)) or int(counts[id]) > int(recipe.ingredients[int(id)]):return false
	return true
func selected(uid: int,ids: Array,lock := false) -> Dictionary:
	if ids.size() > 1000:return {"error":"crafting_selection_too_large"}
	var keys: Array[String] = [];var seen := {};var rows: Array = [];var counts := {}
	for id in ids:
		if not Rules.integer(id) or int(id) <= 0 or seen.has(int(id)):return {"error":"invalid_crafting_selection"}
		seen[int(id)] = true;keys.append(str(int(id)))
	if keys.is_empty():return {"items":rows,"counts":counts}
	var found: Dictionary = await database.query("SELECT i.id,i.item_id,i.guild_id,EXISTS(SELECT 1 FROM world_native_trade_items t WHERE t.item_id=i.id) AS reserved FROM items i WHERE i.id IN (%s) AND i.user_id=%d AND i.room_id=0 ORDER BY i.id%s" % [",".join(keys),uid," FOR UPDATE OF i" if lock else ""])
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.size() != keys.size():return {"error":"crafting_ingredient_not_owned"}
	for row in found.rows:
		if int(row.reserved) != 0:return {"error":"crafting_ingredient_reserved"}
		if row.guild_id != null and int(row.guild_id) > 0:return {"error":"crafting_bound_ingredient_pending"}
		rows.append(row);counts[int(row.item_id)] = int(counts.get(int(row.item_id),0))+1
	return {"items":rows,"counts":counts}
func state(uid: int,peer: int,method: String,params: Dictionary) -> Dictionary:
	if method == "crafting.altars":
		var member: Dictionary = rooms.runtime.membership.get(uid,{})
		if int(member.get("peer",0)) != peer:return {"error":"room_session_required"}
		var found: Dictionary = await database.query("SELECT DISTINCT i.id,i.item_id,b.item_name,b.public_name FROM items i JOIN items_base b ON b.id=i.item_id JOIN crafting_altars_recipes a ON a.altar_id=b.id JOIN crafting_recipes r ON r.id=a.recipe_id AND r.enabled='1' WHERE i.room_id=%d ORDER BY i.id" % int(member.room))
		return {"error":"database_unavailable"} if found.has("error") else {"backend":"godot","altars":found.rows}
	if not Rules.integer(params.get("altarId")):return {"error":"invalid_crafting_altar"}
	var altar := await context(uid,peer,int(params.altarId))
	if altar.has("error"):return altar
	var loaded := await definitions(int(altar.baseId))
	if loaded.has("error"):return loaded
	if method == "crafting.materials":
		if not Rules.integer(params.get("after",0)) or int(params.get("after",0)) < 0:return {"error":"invalid_crafting_cursor"}
		var keys: Array[String] = []
		for id in loaded.ingredients:keys.append(str(int(id)))
		var found: Dictionary = await database.query("SELECT i.id,i.item_id,b.item_name,b.public_name FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.user_id=%d AND i.room_id=0 AND i.id>%d AND COALESCE(i.guild_id,0)=0 AND i.item_id IN (%s) AND NOT EXISTS(SELECT 1 FROM world_native_trade_items t WHERE t.item_id=i.id) ORDER BY i.id LIMIT 101" % [uid,int(params.get("after",0)),",".join(keys)])
		if found.has("error"):return {"error":"database_unavailable"}
		var more: bool = found.rows.size() > 100
		if more:found.rows.resize(100)
		return {"backend":"godot","materials":found.rows,"more":more,"next":int(found.rows[-1].id) if not found.rows.is_empty() else int(params.get("after",0))}
	var learned: Dictionary = await database.query("SELECT recipe FROM users_recipes WHERE user_id=%d" % uid)
	var inventory: Dictionary = await database.query("SELECT i.item_id,COUNT(*) AS amount FROM items i WHERE i.user_id=%d AND i.room_id=0 AND COALESCE(i.guild_id,0)=0 AND NOT EXISTS(SELECT 1 FROM world_native_trade_items t WHERE t.item_id=i.id) GROUP BY i.item_id" % uid)
	if learned.has("error") or inventory.has("error"):return {"error":"database_unavailable"}
	var known: Array = learned.rows.map(func(row):return int(row.recipe))
	if method == "crafting.recipe":
		for recipe in loaded.recipes:
			if str(recipe.product_name) == str(params.get("name","")):return {"backend":"godot","recipe":recipe}
		return {"error":"crafting_recipe_not_found"}
	if method == "crafting.preview":
		if not params.get("items") is Array:return {"error":"invalid_crafting_selection"}
		var selection := await selected(uid,params.items)
		if selection.has("error"):return selection
		var candidates: Array = [];var exact := false
		for recipe in loaded.recipes:
			if matches(recipe,selection.counts) and known.has(int(recipe.id)):return {"backend":"godot","possible":0,"found":false,"alreadyKnown":true}
			if not known.has(int(recipe.id)) and possible(recipe,selection.counts):candidates.append(int(recipe.id));exact = exact or matches(recipe,selection.counts)
		return {"backend":"godot","possible":candidates.size(),"found":exact}
	return {"backend":"godot","altarId":int(altar.altarId),"recipes":loaded.recipes.filter(func(row):return str(row.secret) != "1" or known.has(int(row.id))),"ingredients":loaded.ingredients,"inventory":inventory.rows,"known":known}
func execute(uid: int,peer: int,method: String,params: Dictionary) -> Dictionary:
	if not enabled:return {"error":"native_crafting_not_enabled"}
	if social.peer(uid) != peer:return {"error":"native_crafting_session_required"}
	if method.begins_with("crafting.web."):return await preload("res://web_crafting.gd").new(self).execute(uid,peer,method,params)
	if method in ["crafting.altars","crafting.state","crafting.recipe","crafting.preview","crafting.materials"]:
		var account: Dictionary = await moderation.account(uid)
		if account.has("error"):return account
		return await state(uid,peer,method,params)
	if method not in ["crafting.craft","crafting.secret"]:return {"error":"unknown_crafting_method"}
	if not Receipts.valid(params.get("request")) or not Rules.integer(params.get("altarId")) or int(params.altarId) <= 0:return {"error":"invalid_crafting_request"}
	var secret := method == "crafting.secret";var identity := {"altarId":int(params.altarId),"secret":secret}
	if secret:
		if not params.get("items") is Array or params.items.is_empty() or params.items.size() > 1000:return {"error":"invalid_crafting_selection"}
		var ids: Array = []
		for id in params.items:
			if not Rules.integer(id) or int(id) <= 0 or ids.has(int(id)):return {"error":"invalid_crafting_selection"}
			ids.append(int(id))
		ids.sort();identity.items = ids
	else:
		if not params.get("name") is String or str(params.name).length() > 32:return {"error":"invalid_crafting_recipe"}
		identity.name = str(params.name)
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var user: Dictionary = await moderation.account(uid,true)
	if user.has("error"):return await moderation.abort(str(user.error))
	var previous: Dictionary = await receipts.lookup(uid,str(params.request),"crafting",identity)
	if previous.has("error"):return await moderation.abort(str(previous.error))
	if previous.has("receipt"):await database.rollback();return previous.receipt
	var altar := await context(uid,peer,int(params.altarId),true)
	if altar.has("error"):return await moderation.abort(str(altar.error))
	var loaded := await definitions(int(altar.baseId))
	if loaded.has("error"):return await moderation.abort(str(loaded.error))
	var recipe := {};var materials: Array = []
	if secret:
		var selection := await selected(uid,identity.items,true)
		if selection.has("error"):return await moderation.abort(str(selection.error))
		materials = selection.items
		for row in loaded.recipes:
			if row.available and matches(row,selection.counts):recipe = row;break
	else:
		for row in loaded.recipes:
			if str(row.product_name) == str(identity.name):recipe = row;break
	if recipe.is_empty():return await moderation.abort("crafting_recipe_not_found")
	if not recipe.available:return await moderation.abort("crafting_definition_missing")
	var stock: Dictionary = await database.query("SELECT enabled,limited,remaining FROM crafting_recipes WHERE id=%d FOR UPDATE" % int(recipe.id))
	if stock.has("error"):return await moderation.abort()
	if stock.rows.is_empty() or str(stock.rows[0].enabled) != "1":return await moderation.abort("crafting_recipe_unavailable")
	if str(stock.rows[0].limited) == "1" and int(stock.rows[0].remaining) <= 0:return await moderation.abort("crafting_recipe_sold_out")
	if not secret:
		var base_ids: Array = recipe.ingredients.keys();base_ids.sort()
		for base_id in base_ids:
			var found: Dictionary = await database.query("SELECT i.id,i.item_id,i.guild_id FROM items i WHERE i.user_id=%d AND i.room_id=0 AND i.item_id=%d AND COALESCE(i.guild_id,0)=0 AND NOT EXISTS(SELECT 1 FROM world_native_trade_items t WHERE t.item_id=i.id) ORDER BY i.id LIMIT %d FOR UPDATE OF i" % [uid,int(base_id),int(recipe.ingredients[base_id])])
			if found.has("error"):return await moderation.abort()
			if found.rows.size() != int(recipe.ingredients[base_id]):return await moderation.abort("crafting_ingredients_missing")
			materials.append_array(found.rows)
	var reward: Dictionary = await rewards.item(uid,int(recipe.reward))
	if reward.has("error"):return await moderation.abort(str(reward.error))
	if not reward.has("id"):return await moderation.abort("crafting_reward_unavailable")
	var consumed: Array = []
	for item in materials:consumed.append(int(item.id))
	if consumed.is_empty():return await moderation.abort("invalid_crafting_configuration")
	var tokens: Array[String] = []
	for id in consumed:tokens.append(str(id))
	var removed: Dictionary = await database.query("DELETE FROM items WHERE user_id=%d AND room_id=0 AND id IN (%s)" % [uid,",".join(tokens)])
	if removed.has("error") or int(removed.get("affected",-1)) != consumed.size():return await moderation.abort()
	if str(stock.rows[0].limited) == "1" and not await rewards.write("UPDATE crafting_recipes SET remaining=remaining-1 WHERE id=%d AND remaining>0" % int(recipe.id)):return await moderation.abort()
	var discovered := false;var awards: Array = [];var names: Array = []
	if not str(recipe.achievement).is_empty():names.append(str(recipe.achievement))
	if secret:
		var known: Dictionary = await database.query("SELECT recipe FROM users_recipes WHERE user_id=%d AND recipe=%d FOR UPDATE" % [uid,int(recipe.id)])
		if known.has("error"):return await moderation.abort()
		if known.rows.is_empty():
			if not await rewards.write("INSERT INTO users_recipes(user_id,recipe) VALUES(%d,%d)" % [uid,int(recipe.id)]):return await moderation.abort()
			discovered = true;names.append("AtcgSecret")
	else:names.append("Atcg")
	for name in names:
		var award: Dictionary = await progression.awards.progress(uid,name)
		if award.has("error"):return await moderation.abort(str(award.error))
		awards.append(award)
	var result := {"backend":"godot","success":true,"recipeId":int(recipe.id),"name":str(recipe.product_name),"reward":reward,"items":[int(reward.id)],"consumed":consumed,"discovered":discovered,"awards":awards}
	if (await receipts.save(uid,str(params.request),"crafting",identity,result)).has("error"):return await moderation.abort()
	if social.peer(uid) != peer or int(rooms.runtime.membership.get(uid,{}).get("room",0)) != int(altar.roomId):return await moderation.abort("room_session_required")
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	if social.peer(uid) == peer:social.event.emit([peer],"crafting.crafted",result)
	await progression.publish(uid,awards)
	return result
