extends RefCounted
## The site's own recipes, read from its original table. This is distinct from
## physical altar recipes and never guesses missing classic furniture IDs.
const Mysql = preload("res://mysql.gd")
const Rules = preload("res://room_catalog.gd")
const Receipts = preload("res://native_receipts.gd")
var owner
func _init(crafting):owner = crafting
func definition(row: Dictionary) -> Dictionary:
	var recipe: Variant = JSON.parse_string(str(row.recipe))
	if not recipe is Dictionary or not recipe.get("ingredients") is Array or recipe.ingredients.is_empty():return {"error":"invalid_crafting_configuration"}
	var ingredients := {};var total := 0
	for part in recipe.ingredients:
		if not part is Dictionary or not Rules.integer(part.get("item_id")) or not Rules.integer(part.get("quantity")):return {"error":"invalid_crafting_configuration"}
		var id := int(part.item_id);var quantity := int(part.quantity)
		if id <= 0 or quantity <= 0 or ingredients.has(id):return {"error":"invalid_crafting_configuration"}
		total += quantity
		if total > 1000:return {"error":"invalid_crafting_configuration"}
		ingredients[id] = quantity
	var ids: Array[String] = [str(int(row.item_id))]
	for id in ingredients:ids.append(str(id))
	var bases: Dictionary = await owner.database.query("SELECT id,item_name,public_name FROM items_base WHERE id IN (%s)" % ",".join(ids))
	if bases.has("error"):return {"error":"database_unavailable"}
	var names := {}
	for base in bases.rows:names[int(base.id)] = base
	var missing: Array = []
	for token in ids:
		if not names.has(int(token)):missing.append(int(token))
	return {"id":int(row.id),"rewardId":int(row.item_id),"name":str(names.get(int(row.item_id),{}).get("public_name","Objeto %d" % int(row.item_id))),"ingredients":ingredients,"definitions":names,"available":missing.is_empty(),"missingDefinitions":missing}
func listing(uid: int,params: Dictionary) -> Dictionary:
	if not Rules.integer(params.get("after",0)) or int(params.get("after",0)) < 0:return {"error":"invalid_crafting_cursor"}
	var account: Dictionary = await owner.moderation.account(uid)
	if account.has("error"):return account
	var rows: Dictionary = await owner.database.query("SELECT id,item_id,recipe FROM habboworld_craftings WHERE id>%d ORDER BY id LIMIT 101" % int(params.get("after",0)))
	if rows.has("error"):return {"error":"database_unavailable"}
	var more: bool = rows.rows.size() > 100
	if more:rows.rows.resize(100)
	var recipes: Array = [];var ids := {}
	for row in rows.rows:
		var recipe := await definition(row)
		if recipe.has("error"):return recipe
		recipes.append(recipe)
		for id in recipe.ingredients:ids[int(id)] = true
	var inventory: Array = []
	if not ids.is_empty():
		var keys: Array[String] = []
		for id in ids:keys.append(str(id))
		var found: Dictionary = await owner.database.query("SELECT i.item_id,COUNT(*) AS amount FROM items i WHERE i.user_id=%d AND i.room_id=0 AND COALESCE(i.guild_id,0)=0 AND i.item_id IN (%s) AND NOT EXISTS(SELECT 1 FROM world_native_trade_items t WHERE t.item_id=i.id) GROUP BY i.item_id" % [uid,",".join(keys)])
		if found.has("error"):return {"error":"database_unavailable"}
		inventory = found.rows
	return {"backend":"godot","recipes":recipes,"inventory":inventory,"more":more,"next":int(rows.rows[-1].id) if not rows.rows.is_empty() else int(params.get("after",0))}
func execute(uid: int,peer: int,method: String,params: Dictionary) -> Dictionary:
	if method == "crafting.web.list":return await listing(uid,params)
	if method != "crafting.web.craft":return {"error":"unknown_crafting_method"}
	if not Receipts.valid(params.get("request")) or not Rules.integer(params.get("recipeId")) or int(params.recipeId) <= 0:return {"error":"invalid_crafting_request"}
	var identity := {"recipeId":int(params.recipeId)}
	if (await owner.database.begin()).has("error"):return {"error":"database_unavailable"}
	var user: Dictionary = await owner.moderation.account(uid,true)
	if user.has("error"):return await owner.moderation.abort(str(user.error))
	var previous: Dictionary = await owner.receipts.lookup(uid,str(params.request),"web_crafting",identity)
	if previous.has("error"):return await owner.moderation.abort(str(previous.error))
	if previous.has("receipt"):await owner.database.rollback();return previous.receipt
	var rows: Dictionary = await owner.database.query("SELECT id,item_id,recipe FROM habboworld_craftings WHERE id=%d FOR UPDATE" % int(params.recipeId))
	if rows.has("error"):return await owner.moderation.abort()
	if rows.rows.is_empty():return await owner.moderation.abort("crafting_recipe_not_found")
	var recipe := await definition(rows.rows[0])
	if recipe.has("error"):return await owner.moderation.abort(str(recipe.error))
	if not recipe.available:return await owner.moderation.abort("crafting_definition_missing")
	var consumed: Array = [];var base_ids: Array = recipe.ingredients.keys();base_ids.sort()
	for base_id in base_ids:
		var found: Dictionary = await owner.database.query("SELECT i.id FROM items i WHERE i.user_id=%d AND i.room_id=0 AND i.item_id=%d AND COALESCE(i.guild_id,0)=0 AND NOT EXISTS(SELECT 1 FROM world_native_trade_items t WHERE t.item_id=i.id) ORDER BY i.id LIMIT %d FOR UPDATE OF i" % [uid,int(base_id),int(recipe.ingredients[base_id])])
		if found.has("error"):return await owner.moderation.abort()
		if found.rows.size() != int(recipe.ingredients[base_id]):return await owner.moderation.abort("crafting_ingredients_missing")
		for item in found.rows:consumed.append(int(item.id))
	var reward: Dictionary = await owner.rewards.item(uid,int(recipe.rewardId))
	if reward.has("error"):return await owner.moderation.abort(str(reward.error))
	if not reward.has("id"):return await owner.moderation.abort("crafting_reward_unavailable")
	var keys: Array[String] = []
	for id in consumed:keys.append(str(id))
	var removed: Dictionary = await owner.database.query("DELETE FROM items WHERE user_id=%d AND room_id=0 AND id IN (%s)" % [uid,",".join(keys)])
	if removed.has("error") or int(removed.get("affected",-1)) != consumed.size():return await owner.moderation.abort()
	var result := {"backend":"godot","success":true,"recipeId":int(recipe.id),"name":str(recipe.name),"reward":reward,"items":[int(reward.id)],"consumed":consumed}
	if (await owner.receipts.save(uid,str(params.request),"web_crafting",identity,result)).has("error"):return await owner.moderation.abort()
	if owner.social.peer(uid) != peer:return await owner.moderation.abort("native_crafting_session_required")
	if (await owner.database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	owner.social.event.emit([peer],"crafting.crafted",result)
	return result
