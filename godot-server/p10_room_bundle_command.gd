extends RefCounted
## Trusted in-game :bundle editor. Schema engines are provisioned by startup;
## page, offer, audited command and receipt must be a single InnoDB commit.
const Mysql=preload("res://mysql.gd")
const Numeric=preload("res://clothing_validation.gd")
const KINDS=["RoomBundleCommand"]
var owner_ref: WeakRef
var owner:
	get:return owner_ref.get_ref()
func _init(parent):owner_ref=weakref(parent)
func free_id(table: String) -> Dictionary:
	# Installed catalog_pages.id has no AUTO_INCREMENT. Some installed item
	# catalogues also retain an overflowing AUTO_INCREMENT sentinel. Allocate
	# a real positive gap under next-key locks rather than trusting either.
	# Only these compile-time table names ever reach this SQL identifier.
	if table not in ["catalog_pages","catalog_items"]:return {"error":"invalid_catalog_identity_table"}
	var candidate:=1
	while candidate<=2147483647:
		var rows: Dictionary=await owner.database.query("SELECT id FROM %s WHERE id>=%d ORDER BY id LIMIT 500 FOR UPDATE" % [table,candidate])
		if rows.has("error"):return {"error":"database_unavailable"}
		for row in rows.rows:
			if int(row.id)>candidate:return {"id":candidate}
			candidate=int(row.id)+1
		if rows.rows.size()<500:return {"id":candidate} if candidate<=2147483647 else {"error":"catalog_identity_exhausted"}
	return {"error":"catalog_identity_exhausted"}
func execute(f: Dictionary,kind: String,args: PackedStringArray,key: String) -> Dictionary:
	if args.size()<5:return await owner.unchanged(f,"commands.error.cmd_bundle.missing_params","Indica categoría, créditos, puntos y tipo de puntos.")
	var values: Array=[]
	for text in args.slice(1,5):
		var number: Variant=Numeric.integer(text)
		if number==null:return {"error":"invalid_room_bundle_parameters"}
		values.append(int(number))
	# Original constructors permit signed prices, but live catalogue purchase
	# already rejects negative quotes. Do not create an unusable staff offer.
	if int(values[1])<0 or int(values[2])<0:return {"error":"invalid_room_bundle_prices"}
	if f.room.get("mutating",false):return {"error":"furniture_busy"}
	f.room.mutating=true;var result: Dictionary=await transact(f,kind,args,key,values);f.room.mutating=false;return result
func transact(f: Dictionary,kind: String,args: PackedStringArray,key: String,values: Array) -> Dictionary:
	var begun: Dictionary=await owner.begin(f,kind,args,key,[])
	if begun.has("error"):return begun
	if begun.has("receipt"):return begun.receipt
	var room: Dictionary=await owner.database.query("SELECT id,name,users FROM rooms WHERE id=%d FOR UPDATE" % int(f.roomId))
	if room.has("error") or room.rows.is_empty():return await owner.abort()
	if int(room.rows[0].users)>0:return await owner.abort("room_owned_by_legacy_service")
	var saved: String="room_bundle_"+str(f.roomId)
	var previous: Dictionary=await owner.database.query("SELECT id FROM catalog_pages WHERE caption_save=%s LIMIT 1 FOR UPDATE" % Mysql.sql_text(saved))
	if previous.has("error"):return await owner.abort()
	if not previous.rows.is_empty():await owner.database.rollback();return await owner.unchanged(f,"commands.error.cmd_bundle.duplicate","Ya existe un paquete de esta sala.")
	var account: Dictionary=begun.accounts[int(f.uid)]
	var page_key: Dictionary=await free_id("catalog_pages")
	if page_key.has("error"):return await owner.abort(str(page_key.error))
	var offer_key: Dictionary=await free_id("catalog_items")
	if offer_key.has("error"):return await owner.abort(str(offer_key.error))
	var page_id:=int(page_key.id);var offer_id:=int(offer_key.id)
	var page: Dictionary=await owner.database.query("INSERT INTO catalog_pages(id,parent_id,caption,caption_save,icon_image,visible,enabled,min_rank,page_layout,room_id,page_headline) VALUES(%d,%d,%s,%s,0,'1','1',%d,'room_bundle',%d,'')" % [page_id,int(values[0]),Mysql.sql_text(preload("res://room_text.gd").java_cut("Room Bundle: "+str(room.rows[0].name),128)),Mysql.sql_text(saved),int(account.rank),int(f.roomId)])
	if page.has("error"):return await owner.abort("core_bundle_page_insert_failed")
	var offer: Dictionary=await owner.database.query("INSERT INTO catalog_items(id,page_id,item_ids,catalog_name,cost_credits,cost_points,points_type,song_id,order_number) VALUES(%d,%d,'','room_bundle',%d,%d,%d,0,0)" % [offer_id,page_id,int(values[1]),int(values[2]),int(values[3])])
	if offer.has("error"):return await owner.abort("core_bundle_offer_insert_failed")
	var result: Dictionary=await owner.commit(f,kind,args,key,{"pageId":page_id,"offerId":offer_id,"roomId":int(f.roomId)})
	if not result.has("error"):owner.commands.event.emit([int(f.peer)],"commands.catalog_updated",{"pageId":page_id,"offerId":offer_id})
	return result
