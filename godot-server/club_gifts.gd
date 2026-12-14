extends RefCounted
## CatalogSelectClubGiftEvent: one directly-owned item for each distinct base,
## independent of catalog quantities. The claim counter and receipt are atomic.
const Mysql = preload("res://mysql.gd")
const Receipts = preload("res://native_receipts.gd")
const Text = preload("res://room_text.gd")
const Integer = preload("res://clothing_validation.gd")
var owner_ref: WeakRef
var club:
	get:return owner_ref.get_ref()
var database;var receipts
func _init(owner):owner_ref = weakref(owner);database = owner.database;receipts = Receipts.new(database)
static func days_required(value: String) -> int:
	var parsed: Variant = Integer.integer(value)
	return 0 if parsed == null else int(parsed)
static func bases(value: String) -> Dictionary:
	var ids: Array = []
	for token in value.split(";",false):
		var id: Variant = Integer.integer(token.get_slice(":",0))
		# CatalogItem.getBaseItems skips each malformed/non-positive token and
		# still considers the remaining distinct bases; it does not parse counts.
		if id == null or int(id) <= 0:continue
		if not ids.has(int(id)):ids.append(int(id))
	ids.sort();return {"ids":ids}
func page() -> Dictionary:
	# Original getCatalogPageByLayout requires public enabled/visible rank<2.
	# The installed catalog has one such layout (currently hidden and empty).
	var found: Dictionary = await database.query("SELECT id FROM catalog_pages WHERE LOWER(page_layout)='club_gift' AND enabled='1' AND visible='1' AND min_rank<2 ORDER BY id LIMIT 2")
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.size()>1:return {"error":"ambiguous_club_gift_page"}
	return {"id":0 if found.rows.is_empty() else int(found.rows[0].id)}
func execute(uid: int,peer: int,method: String,params: Dictionary) -> Dictionary:
	if club.social.peer(uid) != peer:return {"error":"native_club_session_required"}
	var claiming := method == "club.claim_gift"
	if claiming and (not params.get("name") is String or str(params.name).is_empty() or Text.java_length(params.name)>255 or str(params.name).to_utf8_buffer().has(0) or not Receipts.valid(params.get("request"))):return {"error":"invalid_club_gift_request"}
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var user: Dictionary = await club.moderation.account(uid,true,false)
	if user.has("error"):return await club.moderation.abort(str(user.error))
	var identity := {"name":str(params.get("name","")).to_lower()}
	if claiming:
		var prior: Dictionary = await receipts.lookup(uid,str(params.request),"club_gift",identity)
		if prior.has("error"):return await club.moderation.abort(str(prior.error))
		if prior.has("receipt"):await database.rollback();return prior.receipt
	var settings: Dictionary = await club.settings(uid)
	if settings.has("error"):return await club.moderation.abort(str(settings.error))
	var subscriptions: Dictionary = await database.query("SELECT subscription_type,timestamp_start,duration,active FROM users_subscriptions WHERE user_id=%d ORDER BY id FOR UPDATE" % uid)
	if subscriptions.has("error"):return await club.moderation.abort()
	var elapsed: int = club.elapsed(subscriptions.rows,club.moderation.now());var total := int(ceil(float(elapsed)/2678400.0));var remaining := total-int(settings.hc_gifts_claimed)
	var selected := await page()
	if selected.has("error"):return await club.moderation.abort(str(selected.error))
	var offers: Array = []
	if int(selected.id)>0:
		var found: Dictionary = await database.query("SELECT id,catalog_name,item_ids,extradata FROM catalog_items WHERE page_id=%d ORDER BY id%s" % [int(selected.id)," FOR UPDATE" if claiming else ""])
		if found.has("error"):return await club.moderation.abort()
		offers = found.rows
	var result := {"backend":"godot","configured":int(selected.id)>0,"pageId":int(selected.id),"pastDays":int(floor(float(elapsed)/86400.0)),"daysTillNext":int(floor(float(total*2678400-elapsed)/86400.0)),"remainingGifts":remaining,"offers":[]}
	if claiming:
		if remaining<1:return await club.moderation.abort("club_gift_none_remaining")
		var candidates: Array = offers.filter(func(row):return str(row.catalog_name).nocasecmp_to(str(params.name)) == 0)
		if candidates.is_empty():return await club.moderation.abort("club_gift_not_found")
		if candidates.size()>1:return await club.moderation.abort("ambiguous_club_gift_name")
		var offer: Dictionary = candidates[0]
		if days_required(str(offer.extradata))>int(result.pastDays):return await club.moderation.abort("club_gift_days_required")
		var plan := bases(str(offer.item_ids))
		if plan.has("error"):return await club.moderation.abort(str(plan.error))
		var delivered: Array = []
		for base_id in plan.ids:
			var item: Dictionary = await club.rewards.item(uid,int(base_id))
			if item.has("error"):return await club.moderation.abort(str(item.error))
			# The original skips individual missing definitions, then consumes a
			# gift; malformed native factories must never invent an item identity.
			if item.has("id"):delivered.append(item)
		if not await club.rewards.write("UPDATE users_settings SET hc_gifts_claimed=hc_gifts_claimed+1 WHERE id=%d AND user_id=%d" % [int(settings.id),uid]):return await club.moderation.abort()
		result = {"backend":"godot","success":true,"name":str(offer.catalog_name),"offerId":int(offer.id),"remainingGifts":remaining-1,"items":delivered}
		if (await receipts.save(uid,str(params.request),"club_gift",identity,result)).has("error"):return await club.moderation.abort()
	else:
		for offer in offers:
			var needed := days_required(str(offer.extradata));var plan := bases(str(offer.item_ids));var products: Array = []
			if not plan.has("error"):
				for id in plan.ids:products.append({"baseId":int(id)})
			result.offers.append({"id":int(offer.id),"name":str(offer.catalog_name),"daysRequired":needed,"available":remaining>0 and needed<=int(result.pastDays) and not plan.has("error"),"products":products})
	if club.social.peer(uid) != peer:return await club.moderation.abort("native_club_session_required")
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	if claiming and club.social.peer(uid) == peer:club.social.event.emit([peer],"club.gift_claimed",result)
	return result
