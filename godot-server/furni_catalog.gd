extends RefCounted
## Original floor/wall offers, including transactional limited serials.
const Mysql = preload("res://mysql.gd")
const Catalog = preload("res://room_catalog.gd")
const Furniture = preload("res://room_furniture.gd")
const Limited = preload("res://limited_catalog.gd")
const Delivery = preload("res://catalog_delivery.gd")
const Special = preload("res://catalog_special_delivery.gd")
const COLUMNS := "ci.id,ci.page_id,ci.catalog_name,ci.item_ids,ci.cost_credits,ci.cost_points,ci.points_type,ci.amount,ci.limited_stack,ci.song_id,ci.extradata,ci.club_only,ci.have_offer,b.id AS base_id,b.sprite_id,b.item_name,b.type,b.interaction_type,b.stack_height,b.multiheight,b.effect_id_male,b.effect_id_female,b.clothing_on_walk,b.allow_gift"
var database
var limited
var rewards
var stage_level_purchase: Callable
var level_purchase_committed: Callable
var room_delivery
var decorate: Callable
var last_purchase := {}
var groups
var unix_seconds: Callable = func():return int(Time.get_unix_time_from_system())

func _init(connection, _wallet = null) -> void:
	database = connection; limited = Limited.new(connection);rewards = preload("res://native_rewards.gd").new(connection)
	room_delivery = preload("res://catalog_room_delivery.gd").new(connection,rewards)
static func purchase_layout(layout: String) -> bool:
	return layout not in ["club_gift","club_buy","vip_buy"]
static func giftable(item: Dictionary) -> bool:
	var plan := Delivery.bundle(str(item.get("item_ids","")),int(item.get("amount",0)))
	return not plan.has("error") and int(plan.count)==1 and plan.items.size()==1 and str(item.get("allow_gift","0")) == "1"
static func needs_data(products: Array) -> String:
	for kind_name in ["pet","badge_display","trophy"]:
		if products.any(func(product):return str(product.get("kind","")) == kind_name):return kind_name
	return ""
static func factory_kinds(products: Array) -> Array:
	var kinds: Array = []
	for product in products:
		var kind_name := str(product.get("kind",""))
		if not kind_name.is_empty() and not kinds.has(kind_name):kinds.append(kind_name)
	return kinds
static func group_bound(products: Array) -> bool:return products.any(func(product):return product.get("groupBound",false))
static func canonical_extra_data(item: Dictionary) -> Variant:
	# CatalogItem.serialize emits product.extraParam; the installed Spaces
	# layout copies that exact field into purchaseOptions.extraData.
	var name := str(item.get("catalog_name",""))
	if name.contains("wallpaper_single") or name.contains("floor_single") or name.contains("landscape_single"):
		var parts := name.split("_",true)
		return str(parts[2]) if parts.size()>2 else ""
	return str(item.get("extradata","")) if str(item.get("item_name","")).to_lower()=="poster" else null

static func discounted_price(price: int, amount: int, offer: bool) -> int:
	if not offer: return price*amount
	var batch := amount/6
	var bonus := (1 if amount%6 == 5 else 0)+batch-1 if batch >= 1 else 0
	var additional := (1 if amount >= 40 else 0)+(1 if amount >= 99 else 0)
	return maxi(0,price*(amount-batch-bonus-additional))

static func supported(item: Dictionary) -> bool:
	if not preload("res://furniture_resource_policy.gd").offer_available(item):return false
	var raw := str(item.get("item_ids",item.get("base_id","")))
	# Bundle fulfillment has its own full plan. The former scalar SQL join may
	# coerce "202:2;273" to 202; never sell that as a single-item native offer.
	if not raw.is_valid_int():return false
	if str(item.item_name).begins_with("bot_") or str(item.item_name).begins_with("rentable_bot_"):return false
	var rental := str(item.item_name) == "hblooza_spacerent5x5" and str(item.interaction_type) == "rentals" and str(item.type) == "s"
	return item.base_id != null and (Furniture.supported(item) or rental) and str(item.type) in ["s","i"] and (str(item.interaction_type) in ["default","rentals","dice"] or str(item.type) == "s") and int(item.amount) == 1 and int(item.limited_stack) >= 0 and int(item.song_id) == 0 and str(item.item_name) not in ["floor","wallpaper","landscape","poster"]

static func multibuy(item: Dictionary) -> bool:
	if str(item.have_offer) != "1" or int(item.amount) != 1 or int(item.limited_stack) != 0: return false
	var content := Delivery.bundle(str(item.get("item_ids",item.get("base_id",""))),int(item.amount))
	if content.has("error") or content.items.size() > 1:return false
	for name in [str(item.catalog_name).to_lower(),str(item.item_name).to_lower()]:
		if name.begins_with("cf_") or name.begins_with("cfc_") or name.begins_with("rentable_bot"): return false
	return true

static func purchase_quantity(item: Dictionary,requested: int) -> Dictionary:
	# CatalogManager.purchaseItem normalizes amount before haveOffer. In
	# particular a count-one bundle can contain more than1000 physical copies.
	if requested<=0 or requested>2147483647:return {"error":"invalid_catalog_purchase"}
	var quantity := requested
	if int(item.limited_stack)>0:quantity = 1
	elif quantity>1:
		if quantity==int(item.amount):quantity = 1
		elif quantity*int(item.amount)>100:return {"error":"catalog_multibuy_unavailable"}
	if quantity>1 and not multibuy(item):return {"error":"catalog_multibuy_unavailable"}
	return {"quantity":quantity}

func fulfillment(item: Dictionary) -> Dictionary:
	if decorate.is_valid():item = decorate.call(item.duplicate(true))
	if not preload("res://furniture_resource_policy.gd").offer_available(item):return {"error":"furniture_graphic_unavailable"}
	if supported(item) and Special.kind(item).is_empty():return {"count":1,"items":{int(item.base_id):1},"products":[{"id":int(item.base_id),"sprite_id":int(item.sprite_id),"type":str(item.type),"amount":1,"kind":"","groupBound":str(item.interaction_type) in ["guild_furni","guild_forum","guild_gate"],"forum":str(item.item_name)=="guild_forum"}],"levelExchange":exchange_furniture(str(item.item_name))}
	if int(item.limited_stack) < 0:return {"error":"catalog_special_delivery_pending"}
	var plan := Delivery.bundle(str(item.item_ids),int(item.amount))
	if plan.has("error"):return plan
	if int(plan.count) == 0 or int(item.limited_stack) > 0 and int(plan.count) != 1:return {"error":"catalog_special_delivery_pending"}
	var keys: Array = plan.items.keys();keys.sort();var ids: PackedStringArray = []
	for id in keys:ids.append(str(int(id)))
	var found: Dictionary = await database.query("SELECT id AS base_id,sprite_id,item_name,type,interaction_type,stack_height,multiheight,effect_id_male,effect_id_female,clothing_on_walk,allow_gift FROM items_base WHERE id IN(%s) ORDER BY id" % ",".join(ids))
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.size() != keys.size():return {"error":"catalog_reward_definition_missing"}
	var products: Array = [];var physical := 0
	var badge_names: Array[String] = []
	var exchanges := false
	for base in found.rows:
		# Reuse the scalar authority only for ordinary unbound products. A
		# composite offer must never erase another factory's required payload.
		var scalar: Dictionary = item.duplicate();scalar.merge(base,true);scalar.item_ids = str(base.base_id);scalar.amount = 1
		if decorate.is_valid():scalar = decorate.call(scalar)
		var kind_name := Special.kind(base)
		if kind_name=="badge":badge_names.append(str(base.item_name))
		exchanges = exchanges or exchange_furniture(str(base.item_name))
		if decorate.is_valid() and str(base.type) in ["s","i"] and kind_name not in ["bot","pet","floor","wallpaper","landscape","poster","clothing"] and not Furniture.supported(scalar) and not supported(scalar):return {"error":"catalog_special_delivery_pending"}
		if kind_name.is_empty() and not supported(scalar):return {"error":"catalog_special_delivery_pending"}
		products.append({"id":int(base.base_id),"sprite_id":int(base.sprite_id),"type":str(base.type),"amount":int(plan.items[int(base.base_id)]),"kind":kind_name,"groupBound":str(base.interaction_type) in ["guild_furni","guild_forum","guild_gate"],"forum":str(base.item_name)=="guild_forum"})
		physical += int(plan.items[int(base.base_id)])*Special.count(base)
	return {"count":physical,"items":plan.items,"products":products,"levelBadges":badge_names,"levelExchange":exchanges}

static func exchange_furniture(name: String) -> bool:
	return name.begins_with("CF_") or name.begins_with("CFC_") or name.begins_with("DF_") or name.begins_with("PF_")

func account(uid: int, lock := false) -> Dictionary:
	var result: Dictionary = await database.query("SELECT u.id,u.rank,u.credits,u.online,u.disabled,p.acc_infinite_credits,p.acc_infinite_points FROM users u LEFT JOIN permissions p ON p.id=u.rank WHERE u.id=%d%s" % [uid," FOR UPDATE OF u" if lock else ""])
	if result.has("error"): return {"error":"database_unavailable"}
	if result.rows.is_empty() or str(result.rows[0].disabled) != "0": return {"error":"account_unavailable"}
	if str(result.rows[0].online) != "0": return {"error":"account_owned_by_legacy_service"}
	return result.rows[0]

func page(user: Dictionary, id: int) -> Dictionary:
	var result: Dictionary = await database.query("SELECT id,caption,parent_id,page_layout,club_only,vip_only FROM catalog_pages WHERE id=%d AND min_rank<=%d AND enabled='1' AND visible='1'" % [id,int(user.rank)])
	if result.has("error"): return {"error":"database_unavailable"}
	return result.rows[0] if not result.rows.is_empty() else {"error":"catalog_page_unavailable"}

func pages(uid: int) -> Dictionary:
	var user := await account(uid)
	if user.has("error"): return user
	var result: Dictionary = await database.query("SELECT id,parent_id,caption AS name,page_layout AS layout,club_only,vip_only FROM catalog_pages WHERE min_rank<=%d AND visible='1' AND enabled='1' ORDER BY order_num,caption,id LIMIT 5001" % int(user.rank))
	if result.has("error"): return {"error":"database_unavailable"}
	if result.rows.size() > 5000: return {"error":"catalog_tree_pagination_pending"}
	var children := {}; var known := {}; var seen := {}; var ordered: Array = []
	for entry in result.rows:
		known[int(entry.id)] = true
		var parent := int(entry.parent_id)
		if not children.has(parent): children[parent] = []
		children[parent].append(entry)
	for entry in result.rows:
		if not known.has(int(entry.parent_id)): flatten(entry,children,seen,ordered,0)
	# Corrupt cycles cannot hang the renderer or hide unrelated catalog pages.
	for entry in result.rows:
		if not seen.has(int(entry.id)): flatten(entry,children,seen,ordered,0)
	return {"backend":"godot","pages":ordered}

func flatten(entry: Dictionary, children: Dictionary, seen: Dictionary, ordered: Array, depth: int) -> void:
	if depth > 128: return
	var id := int(entry.id)
	if seen.has(id): return
	seen[id] = true; var value := entry.duplicate(); value.id = id; value.depth = mini(depth,20); ordered.append(value)
	for child in children.get(id,[]): flatten(child,children,seen,ordered,depth+1)

func offers(uid: int, params: Dictionary) -> Dictionary:
	if not Catalog.integer(params.get("pageId")) or not Catalog.integer(params.get("after",0)) or int(params.get("after",0)) < 0: return {"error":"invalid_catalog_page"}
	var user := await account(uid)
	if user.has("error"): return user
	var selected := await page(user,int(params.pageId))
	if selected.has("error"): return selected
	if str(selected.page_layout) in ["club_buy","vip_buy"]:return await club_offers(selected,int(params.get("after",0)))
	if str(selected.page_layout)=="room_bundle":
		room_delivery.rewards = rewards
		var room_plan: Dictionary = await room_delivery.inspect(uid,int(selected.id),false,int(unix_seconds.call()))
		if room_plan.has("error"):return room_plan
		return {"backend":"godot","pageId":int(selected.id),"name":str(selected.caption),"more":false,"next":0,"offers":[{"id":int(room_plan.offer.id),"name":str(room_plan.offer.catalog_name),"credits":int(room_plan.credits),"points":int(room_plan.points),"pointsType":int(room_plan.pointsType),"amount":1,"multibuy":false,"supported":true,"giftable":false,"requiresData":false,"dataKind":"","factoryKinds":["room_bundle"],"requiresGroup":false,"products":[],"deliveryCount":0}]}
	var result: Dictionary = await database.query("SELECT %s FROM catalog_items ci LEFT JOIN items_base b ON b.id=ci.item_ids WHERE ci.page_id=%d AND ci.id>%d ORDER BY ci.id LIMIT 51" % [COLUMNS,int(selected.id),int(params.get("after",0))])
	if result.has("error"): return {"error":"database_unavailable"}
	var more: bool = result.rows.size() > 50
	if more: result.rows.resize(50)
	var cursor := int(result.rows[-1].id) if more and not result.rows.is_empty() else 0
	var values: Array = []
	for item in result.rows:
		if not preload("res://furniture_resource_policy.gd").offer_available(item):continue
		if int(item.limited_stack) > 0 and not await attach_stock(item): return {"error":"database_unavailable"}
		var delivery := await fulfillment(item)
		if delivery.get("error") == "database_unavailable":return delivery
		values.append({"id":int(item.id),"name":str(item.catalog_name),"credits":int(item.cost_credits),"points":int(item.cost_points),"pointsType":int(item.points_type),"amount":int(item.amount),"multibuy":multibuy(item),"supported":not delivery.has("error") and purchase_layout(str(selected.page_layout)),"giftable":giftable(item),"requiresData":not needs_data(delivery.get("products",[])).is_empty(),"dataKind":needs_data(delivery.get("products",[])),"factoryKinds":factory_kinds(delivery.get("products",[])),"requiresGroup":group_bound(delivery.get("products",[])),"products":delivery.get("products",[]),"deliveryCount":int(delivery.get("count",0))})
		var canonical: Variant = canonical_extra_data(item)
		if canonical is String:values[-1]["extraData"] = canonical
		if int(item.limited_stack) > 0: values[-1]["limited"] = Limited.view(item)
	return {"backend":"godot","pageId":int(selected.id),"name":str(selected.caption),"offers":values,"more":more,"next":cursor}

func attach_stock(item: Dictionary) -> bool:
	var stock: Dictionary = await database.query("SELECT JSON_OBJECT('total',COUNT(*),'remaining',COALESCE(SUM(user_id=0),0)) AS stock_data FROM catalog_items_limited WHERE catalog_item_id=%d" % int(item.id))
	if stock.has("error"): return false
	item.stock_data = stock.rows[0].stock_data
	return true
func club_offers(selected: Dictionary,after: int) -> Dictionary:
	var found: Dictionary = await database.query("SELECT id,name,days,credits,points,points_type,type,deal FROM catalog_club_offers WHERE enabled='1' AND id>%d ORDER BY id LIMIT 51" % after)
	if found.has("error"):return {"error":"database_unavailable"}
	var more: bool = found.rows.size()>50
	if more:found.rows.resize(50)
	var offers: Array = []
	for offer in found.rows:offers.append({"id":int(offer.id),"name":str(offer.name),"days":int(offer.days),"credits":int(offer.credits),"points":int(offer.points),"pointsType":int(offer.points_type),"amount":1,"multibuy":true,"supported":rewards.subscription_created.is_valid(),"giftable":false,"requiresData":false,"factoryKinds":["club"],"products":[],"deliveryCount":0,"subscription":"HABBO_CLUB"})
	return {"backend":"godot","pageId":int(selected.id),"name":str(selected.caption),"offers":offers,"more":more,"next":int(found.rows[-1].id) if more and not found.rows.is_empty() else 0}
func inspect_club(selected: Dictionary,params: Dictionary,lock: bool) -> Dictionary:
	var found: Dictionary = await database.query("SELECT id,name,days,credits,points,points_type,type,deal FROM catalog_club_offers WHERE id=%d AND enabled='1'%s" % [int(params.offerId)," FOR UPDATE" if lock else ""])
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.is_empty():return {"error":"catalog_offer_unavailable"}
	var offer: Dictionary = found.rows[0];var quantity := int(params.quantity);var days := int(offer.days)*quantity;var credits := int(offer.credits)*quantity;var points := int(offer.points)*quantity
	if days<1 or days*86400>2147483647 or credits<0 or credits>2147483647 or points<0 or points>2147483647:return {"error":"invalid_catalog_price"}
	return {"item":{"id":int(offer.id),"catalog_name":str(offer.name),"limited_stack":0,"factory":"club","days":days,"delivery":{"count":0,"products":[]}},"credits":credits,"points":points,"pointsType":int(offer.points_type),"quantity":quantity,"deliveryCount":0,"groupId":0,"layout":str(selected.page_layout)}
func purchase_log(uid: int,item: Dictionary,ids: Array,credits: int,points: int,quantity: int,now: int) -> Dictionary:
	var storage: Dictionary = await rewards.catalog_special.storage("logs_shop_purchases")
	if storage.has("error"):return storage
	var encoded: Array[String] = []
	for id in ids:encoded.append(str(int(id)))
	var stored: Dictionary = await database.query("INSERT INTO logs_shop_purchases(timestamp,user_id,catalog_item_id,item_ids,catalog_name,cost_credits,cost_points,points_type,amount) VALUES(%d,%d,%d,%s,%s,%d,%d,%d,%d)" % [now,uid,int(item.id),Mysql.sql_text(";".join(encoded)),Mysql.sql_text(str(item.catalog_name)),credits,points,int(item.points_type),quantity])
	return {"error":"database_unavailable"} if stored.has("error") else {}

func inspect_offer(uid: int, user: Dictionary, params: Dictionary, lock := false, targeted := false) -> Dictionary:
	var selected: Dictionary
	if targeted:
		var layout: Dictionary = await database.query("SELECT id,page_layout,club_only,vip_only FROM catalog_pages WHERE id=%d" % int(params.pageId))
		if layout.has("error"):return {"error":"database_unavailable"}
		selected = layout.rows[0] if not layout.rows.is_empty() else {"id":int(params.pageId),"page_layout":"default_3x3","club_only":"0","vip_only":"0"}
	else:selected = await page(user,int(params.pageId))
	if selected.has("error"): return selected
	if str(selected.page_layout) in ["club_buy","vip_buy"]:return await inspect_club(selected,params,lock)
	if str(selected.page_layout)=="room_bundle":
		room_delivery.rewards = rewards
		var room_plan: Dictionary = await room_delivery.inspect(uid,int(selected.id),lock,int(unix_seconds.call()))
		if room_plan.has("error"):return room_plan
		return {"item":{"id":int(room_plan.offer.id),"factory":"room_bundle","catalog_name":str(room_plan.offer.catalog_name),"limited_stack":0,"delivery":{"count":0,"products":[]}},"credits":int(room_plan.credits),"points":int(room_plan.points),"pointsType":int(room_plan.pointsType),"quantity":1,"deliveryCount":0,"groupId":0,"layout":"room_bundle"}
	if not purchase_layout(str(selected.page_layout)):return {"error":"catalog_special_delivery_pending"}
	var result: Dictionary = await database.query("SELECT %s FROM catalog_items ci LEFT JOIN items_base b ON b.id=ci.item_ids WHERE ci.id=%d AND ci.page_id=%d%s" % [COLUMNS,int(params.offerId),int(params.pageId)," FOR UPDATE OF ci" if lock else ""])
	if result.has("error"): return {"error":"database_unavailable"}
	if result.rows.is_empty():
		# The last unit may already have moved to the sold-out catalog page.
		# Reveal no product/page metadata, only the definitive exhaustion error.
		var moved: Dictionary = await database.query("SELECT ci.limited_stack,(SELECT JSON_OBJECT('total',COUNT(*),'remaining',COALESCE(SUM(sl.user_id=0),0)) FROM catalog_items_limited sl WHERE sl.catalog_item_id=ci.id) AS stock_data FROM catalog_items ci WHERE ci.id=%d" % int(params.offerId))
		if moved.has("error"): return {"error":"database_unavailable"}
		if not moved.rows.is_empty() and int(moved.rows[0].limited_stack) > 0 and int(Limited.view(moved.rows[0]).remaining) == 0: return {"error":"catalog_limited_sold_out"}
		return {"error":"catalog_offer_unavailable"}
	var item: Dictionary = result.rows[0]
	var delivery := await fulfillment(item)
	if delivery.has("error"):return delivery
	item.delivery = delivery
	var group_id := 0
	if group_bound(delivery.products):
		if groups == null or not groups.enabled or not Catalog.integer(params.get("groupId")) or int(params.groupId) <= 0:return {"error":"catalog_group_required"}
		group_id = int(params.groupId)
		var current: Dictionary = await groups.group(group_id)
		if current.has("error"):return current
		if lock:
			var room: Dictionary = await groups.rooms.catalog.room(int(current.room_id),true)
			if room.has("error"):return room
			if int(room.users) != 0:return {"error":"room_owned_by_legacy_service"}
			if int(room.guild_id) != group_id:return {"error":"group_room_changed"}
			current = await groups.group(group_id,true)
			if current.has("error"):return current
		if current.server_scope != null and str(current.server_scope) != groups.rooms.scope:return {"error":"group_authority_not_migrated"}
		if not await groups.rooms.owns(int(current.room_id)):return {"error":"group_authority_not_migrated"}
		if not preload("res://group_rules.gd").member(await groups.rank(group_id,uid,lock)):return {"error":"group_member_required"}
		if int(item.limited_stack) != 0:return {"error":"catalog_special_delivery_pending"}
	# Lock the offer before accessing stock. A stock subquery in the locking
	# SELECT can take shared serial locks before waiting for the offer row,
	# producing a lock inversion against the winning serial UPDATE.
	if int(item.limited_stack) > 0 and not await attach_stock(item): return {"error":"database_unavailable"}
	if str(item.club_only) == "1" or str(selected.club_only) == "1" or str(selected.vip_only) == "1":
		var club: Dictionary = await database.query("SELECT 1 FROM users_subscriptions WHERE user_id=%d AND UPPER(subscription_type)='HABBO_CLUB' AND active=1 AND timestamp_start+duration>%d LIMIT 1" % [uid,int(unix_seconds.call())])
		if club.has("error"): return {"error":"database_unavailable"}
		if club.rows.is_empty(): return {"error":"catalog_club_required"}
	var normalized := purchase_quantity(item,int(params.quantity))
	if normalized.has("error"):return normalized
	var quantity := int(normalized.quantity)
	if int(item.limited_stack) > 0 and int(Limited.view(item).remaining) <= 0: return {"error":"catalog_limited_sold_out"}
	if int(item.cost_credits) < 0 or int(item.cost_points) < 0: return {"error":"invalid_catalog_price"}
	var credits := discounted_price(int(item.cost_credits),quantity,multibuy(item)); var points := discounted_price(int(item.cost_points),quantity,multibuy(item))
	if credits > 2147483647 or points > 2147483647: return {"error":"invalid_catalog_price"}
	for kind_name in ["bot","pet"]:
		if str(selected.page_layout) in (["bots"] if kind_name == "bot" else ["pets","pets2","pets3"]) and delivery.products.any(func(product):return str(product.get("kind","")) == kind_name):
			var capacity: Dictionary = await rewards.catalog_special.companions.capacity(uid,kind_name)
			if capacity.has("error"):return capacity
	return {"item":item,"credits":credits,"points":points,"pointsType":int(item.points_type),"quantity":quantity,"deliveryCount":quantity*int(delivery.count),"groupId":group_id,"layout":str(selected.page_layout)}

static func valid(params: Dictionary) -> bool:
	for key in ["pageId","offerId","quantity"]:
		if not Catalog.integer(params.get(key)) or int(params[key]) <= 0: return false
	return int(params.quantity) <= 2147483647 and params.get("extraData","") is String and preload("res://room_text.gd").java_length(str(params.get("extraData","")))<=65535 and not str(params.get("extraData","")).to_utf8_buffer().has(0)

func quote(uid: int, params: Dictionary) -> Dictionary:
	if not valid(params): return {"error":"invalid_catalog_purchase"}
	var user := await account(uid)
	if user.has("error"): return user
	var result := await inspect_offer(uid,user,params)
	if result.has("error"): return result
	if int(result.item.limited_stack) > 0: result["limited"] = Limited.view(result.item)
	result.erase("item"); result.backend = "godot"; return result

func abort(error := "database_unavailable") -> Dictionary:
	await database.rollback(); return {"error":error}

func buy(uid: int, params: Dictionary, targeted := {}) -> Dictionary:
	if (targeted.is_empty() and not valid(params)) or not params.get("request") is String:return {"error":"invalid_catalog_purchase"}
	if params.has("groupId") and (not Catalog.integer(params.groupId) or int(params.groupId) < 0):return {"error":"catalog_group_required"}
	var pattern := RegEx.new(); pattern.compile("^[a-zA-Z0-9-]{16,80}$")
	if pattern.search(params.request) == null: return {"error":"invalid_purchase_request"}
	var identity: Array = ["catalog",int(params.pageId),int(params.offerId),int(params.quantity)] if targeted.is_empty() else ["targeted",int(params.offerId),int(params.quantity)]
	if int(params.get("groupId",0)) > 0:identity.append(int(params.groupId))
	if not str(params.get("extraData","")).is_empty():identity.append({"extraData":str(params.extraData)})
	var signature := JSON.stringify(identity).sha256_text()
	var begun: Dictionary = await database.begin()
	if begun.has("error"): return {"error":"database_unavailable"}
	var user := await account(uid,true)
	if user.has("error"): return await abort(str(user.error))
	# The user row already serializes this account's immutable receipts. Locking
	# a missing receipt also locks an index gap: another buyer can hold that gap
	# while waiting for our offer, preventing our receipt INSERT from committing.
	var previous: Dictionary = await database.query("SELECT signature,result FROM world_native_purchases WHERE user_id=%d AND request_key=%s" % [uid,Mysql.sql_text(params.request)])
	if previous.has("error"): return await abort()
	if not previous.rows.is_empty():
		if str(previous.rows[0].signature) != signature: return await abort("purchase_request_conflict")
		var receipt = JSON.parse_string(str(previous.rows[0].result)); await database.rollback()
		if not receipt is Dictionary: return {"error":"invalid_purchase_receipt"}
		receipt.replayed = true; return receipt
	var now := int(unix_seconds.call())
	var config: Dictionary = await database.query("SELECT e.key,e.value FROM emulator_settings e WHERE e.key IN ('hotel.catalog.purchase.cooldown','hotel.inventory.max.items')")
	if config.has("error"): return await abort()
	var cooldown := 1; var maximum := 100000
	for entry in config.rows:
		if str(entry.key) == "hotel.catalog.purchase.cooldown": cooldown = maxi(0,int(entry.value))
		else: maximum = maxi(0,int(entry.value))
	if now-int(last_purchase.get(uid,-2147483648)) < cooldown: return await abort("catalog_purchase_rate_limited")
	last_purchase[uid] = now
	var tracker := {}
	if not targeted.is_empty():
		tracker = await targeted.lock.call(uid,int(params.offerId),int(params.quantity),now)
		if tracker.has("error"):return await abort(str(tracker.error))
		params = params.duplicate()
		params.pageId = int(tracker.pageId);params.offerId = int(tracker.itemId);params.quantity = int(tracker.quantity)
	var plan := await inspect_offer(uid,user,params,true,not targeted.is_empty())
	if plan.has("error"): return await abort(str(plan.error))
	var level_flags := {}
	if stage_level_purchase.is_valid() and str(plan.item.get("factory","")).is_empty():
		var delivery: Dictionary = plan.item.delivery
		var badge_codes: Array = delivery.get("levelBadges",[])
		var owned_badge := false
		if not badge_codes.is_empty():
			var quoted: PackedStringArray = []
			for code in badge_codes:quoted.append(Mysql.sql_text(str(code)))
			var found: Dictionary = await database.query("SELECT 1 FROM users_badges WHERE user_id=%d AND badge_code IN (%s) LIMIT 1" % [uid,",".join(quoted)])
			if found.has("error"):return await abort()
			owned_badge = not found.rows.is_empty()
		level_flags = {"original":true,"ownedBadge":owned_badge,"exchange":bool(delivery.get("levelExchange",false))}
	if not tracker.is_empty() and (int(plan.points)>0 and int(plan.pointsType)!=int(tracker.pointsType) or int(plan.credits)>int(tracker.credits)*int(plan.quantity) or int(plan.points)>int(tracker.points)*int(plan.quantity)):
		return await abort("target_offer_price_changed")
	var serial: Dictionary = {}
	if int(plan.item.limited_stack) > 0:
		serial = await limited.reserve(uid,plan.item,now)
		if serial.has("error"): return await abort(str(serial.error))
	var count: Dictionary = await database.query("SELECT COUNT(*) AS n FROM items WHERE user_id=%d AND room_id=0" % uid)
	if count.has("error"): return await abort()
	if int(count.rows[0].n) > maximum: return await abort("catalog_inventory_full")
	var currency: Dictionary = await database.query("SELECT amount FROM users_currency WHERE user_id=%d AND type=%d FOR UPDATE" % [uid,int(plan.pointsType)])
	if currency.has("error"): return await abort()
	var available := int(currency.rows[0].amount) if not currency.rows.is_empty() else 0
	if int(user.credits) < int(plan.credits) or available < int(plan.points): return await abort("catalog_insufficient_balance")
	var charged_credits := 0 if str(user.acc_infinite_credits) == "1" else int(plan.credits)
	var charged_points := 0 if str(user.acc_infinite_points) == "1" else int(plan.points)
	if charged_credits > 0:
		var debit: Dictionary = await database.query("UPDATE users SET credits=credits-%d WHERE id=%d" % [charged_credits,uid])
		if debit.has("error"): return await abort()
	if charged_points > 0:
		var debit: Dictionary = await database.query("UPDATE users_currency SET amount=amount-%d WHERE user_id=%d AND type=%d" % [charged_points,uid,int(plan.pointsType)])
		if debit.has("error"): return await abort()
	var ids: Array = [];var effects: Array = [];var badges: Array = [];var bots: Array = [];var pets: Array = [];var awards: Array = [];var serials: Array = [];var subscription := {};var created_rooms: Array = []
	var input_data := str(params.get("extraData",str(int(plan.groupId)) if int(plan.groupId)>0 else ""))
	if str(plan.item.get("factory","")) == "club":
		subscription = await rewards.subscription(uid,"HABBO_CLUB",int(plan.item.days)*86400,now)
		if subscription.has("error"):return await abort(str(subscription.error))
	elif str(plan.item.get("factory",""))=="room_bundle":
		room_delivery.rewards = rewards
		var staged_room: Dictionary = await room_delivery.stage(uid,int(params.pageId),now)
		if staged_room.has("error"):return await abort(str(staged_room.error))
		created_rooms = staged_room.get("rooms",[]);badges.append_array(staged_room.get("badges",[]));awards.append_array(staged_room.get("awards",[]))
	for n in range(int(plan.quantity)):
		for product in plan.item.delivery.products:
			for _copy in range(int(product.amount)):
				if not str(product.get("kind","")).is_empty():
					var context := {"extraData":input_data,"layout":str(plan.get("layout","")),"limited":serial}
					if not serial.is_empty() and str(product.kind) == "teleport":
						context.serial_allocator = func():return await limited.reserve(uid,plan.item,now,false)
						context.serial_deliver = func(id,current_serial):return await limited.deliver(uid,int(params.offerId),int(id),current_serial,now)
					var staged: Dictionary = await rewards.catalog_special.stage(uid,int(product.id),plan.item,now,context)
					if staged.has("error"):return await abort(str(staged.error))
					if staged.get("duplicateBadge",false) and plan.item.delivery.products.size()==1:return await abort("catalog_badge_already_owned")
					for physical_item in staged.get("items",[]):
						ids.append(int(physical_item.id))
						if not serial.is_empty() and str(product.kind) != "teleport":
							var sold: Dictionary = await limited.deliver(uid,int(params.offerId),int(physical_item.id),serial,now)
							if sold.has("error"):return await abort(str(sold.error))
					serials.append_array(staged.get("limitedItems",[]));effects.append_array(staged.get("effects",[]));badges.append_array(staged.get("badges",[]));bots.append_array(staged.get("bots",[]));pets.append_array(staged.get("pets",[]));awards.append_array(staged.get("awards",[]))
					continue
				var numbering := "0:0" if serial.is_empty() else "%d:%d" % [int(serial.total),int(serial.number)]
				var bound: bool = bool(product.get("groupBound",false))
				var added: Dictionary = await database.query("INSERT INTO items(user_id,item_id,extra_data,limited_data,guild_id) VALUES(%d,%d,%s,%s,%d)" % [uid,int(product.id),Mysql.sql_text("" if bound else input_data),Mysql.sql_text(numbering),int(plan.groupId) if bound else 0])
				if added.has("error"): return await abort()
				ids.append(int(added.insert_id))
				if not serial.is_empty():
					var delivered: Dictionary = await limited.deliver(uid,int(params.offerId),int(added.insert_id),serial,now)
					if delivered.has("error"): return await abort(str(delivered.error))
	if int(plan.groupId) > 0 and plan.item.delivery.products.any(func(product):return product.get("forum",false)):
		if not (await database.query("UPDATE guilds SET forum='1' WHERE id=%d" % int(plan.groupId))).has("affected"):return await abort()
		if not (await database.query("INSERT INTO world_native_groups(group_id,server_scope,revision) VALUES(%d,%s,1) ON DUPLICATE KEY UPDATE revision=revision+1" % [int(plan.groupId),Mysql.sql_text(groups.rooms.scope)])).has("affected"):return await abort()
	if str(plan.item.get("factory","")) not in ["club","room_bundle"]:
		var logged := await purchase_log(uid,plan.item,ids,int(plan.credits),int(plan.points),int(plan.quantity),now)
		if logged.has("error"):return await abort(str(logged.error))
	var receipt := {"request":str(params.request),"kind":"catalog","offerId":int(params.offerId),"pageId":int(params.pageId),"quantity":int(plan.quantity),"credits":charged_credits,"points":charged_points,"pointsType":int(plan.pointsType),"items":ids}
	if not level_flags.is_empty():
		receipt.levelCatalog = level_flags
		var gained: Dictionary = await stage_level_purchase.call(uid,receipt)
		if gained.has("error"):return await abort(str(gained.error))
		if gained.get("changed",false):receipt.levelExperience = gained
	receipt.merge({"effects":effects,"badges":badges,"bots":bots,"pets":pets,"awards":awards,"limitedItems":serials},true)
	if not subscription.is_empty():receipt.subscription = subscription
	if not created_rooms.is_empty():receipt.rooms = created_rooms
	if int(plan.groupId)>0:receipt.groupId = int(plan.groupId)
	if not serial.is_empty(): receipt["limited"] = {"number":int(serial.number),"total":int(serial.total),"remaining":int(serial.remaining)}
	if not serials.is_empty():receipt.limited = {"number":int(serials[0].number),"total":int(serials[0].total),"remaining":int(serials[-1].remaining)}
	if not tracker.is_empty():
		var tracked: Dictionary = await targeted.record.call(uid,tracker,int(plan.quantity),now)
		if tracked.has("error"):return await abort(str(tracked.error))
		receipt.targetOfferId = int(tracker.id)
	var recorded: Dictionary = await database.query("INSERT INTO world_native_purchases(user_id,request_key,signature,result) VALUES(%d,%s,%s,%s)" % [uid,Mysql.sql_text(params.request),Mysql.sql_text(signature),Mysql.sql_text(JSON.stringify(receipt))])
	if recorded.has("error"): return await abort()
	var committed: Dictionary = await database.commit()
	if committed.has("error"):return {"error":"database_commit_uncertain","request":params.request}
	if not level_flags.is_empty() and level_purchase_committed.is_valid():level_purchase_committed.call(uid,receipt)
	return receipt
