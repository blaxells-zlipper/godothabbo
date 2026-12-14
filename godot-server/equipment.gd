extends RefCounted
## Native equipment rules. Legacy equipment.buy still queues the live Java wallet;
## economy.gd settles opted-in native sessions and broadcasts their figures.
const Mysql = preload("res://mysql.gd")
var database
var tree: SceneTree
var catalog: Dictionary
var appearance_data: Dictionary
var products: Dictionary = {}
var sets: Dictionary = {}
var rng := RandomNumberGenerator.new()

func _init(connection, scene_tree: SceneTree) -> void:
	database = connection; tree = scene_tree; rng.randomize()
	catalog = JSON.parse_string(FileAccess.get_file_as_string("res://data/equipment-catalog.json"))
	appearance_data = JSON.parse_string(FileAccess.get_file_as_string("res://data/appearance-catalog.json"))
	for item in catalog.products: products[str(item.key)] = item
	var library = JSON.parse_string(FileAccess.get_file_as_string("res://data/wardrobe-library.json"))
	for entry in library.entries: sets[str(entry.type)+"-"+str(int(entry.id))] = entry

func write(sql: String) -> bool:
	var result: Dictionary = await database.query(sql)
	return not result.has("error")

func abort(message := "database_unavailable") -> Dictionary:
	await database.rollback(); return {"error":message}

func user(uid: int, lock := false) -> Dictionary:
	var result: Dictionary = await database.query("SELECT id,look,gender,credits,online,disabled FROM users WHERE id=%d%s" % [uid," FOR UPDATE" if lock else ""])
	if result.has("error"): return {"error":"database_unavailable"}
	return result.rows[0] if not result.rows.is_empty() else {"error":"Personaje no encontrado."}

static func starter_outfit(character_class: String) -> Dictionary:
	return {"chest":["Túnica gastada de aprendiz","ch-1958-89-91"],"pants":["Pantalones de aprendiz","lg-270-91"],"boots":["Zapatos usados","sh-290-91"]} if character_class == "mage" else {"chest":["Camisa gastada de recluta","ch-210-90"],"pants":["Pantalones de recluta","lg-280-91"],"boots":["Botas usadas","sh-290-91"]}

static func traits(figure: String, keep: bool) -> String:
	return ".".join(Array(figure.split(".")).filter(func(part):return (str(part).get_slice("-",0) in ["hr","hd"]) == keep and not str(part).is_empty()))

func ensure_equipment(uid: int, native := false) -> Dictionary:
	var started: Dictionary = await database.begin()
	if started.has("error"): return {"error":"database_unavailable"}
	var account := await user(uid,true)
	if account.has("error"): return await abort(str(account.error))
	if native and (str(account.online) != "0" or str(account.disabled) != "0"): return await abort("account_owned_by_legacy_service")
	var result: Dictionary = await database.query("SELECT base_figure,figure,starter_version FROM world_equipment_state WHERE user_id=%d" % uid)
	if result.has("error"): return await abort()
	if result.rows.is_empty():
		var base: Array[String] = []; var groups := {}
		for part in str(account.look).split("."):
			var bits := part.split("-"); var product: Dictionary = products.get(bits[0]+"-"+(bits[1] if bits.size() > 1 else ""),{})
			if bits[0] == "hr": base.append(part)
			if product.is_empty(): base.append(part)
			else:
				if not groups.has(product.slot): groups[product.slot] = []
				groups[product.slot].append(part)
		if not await write("INSERT INTO world_equipment_state(user_id,base_figure,figure) VALUES(%d,%s,%s)" % [uid,Mysql.sql_text(".".join(base)),Mysql.sql_text(account.look)]): return await abort()
		for slot in groups:
			if not await write("INSERT INTO world_equipment_owned(user_id,product_key,name,slot,category,figure,equipped) VALUES(%d,'starter',%s,%s,'casual',%s,1)" % [uid,Mysql.sql_text("Equipo inicial · "+str(catalog.slots[slot])),Mysql.sql_text(slot),Mysql.sql_text(".".join(groups[slot]))]): return await abort()
	elif not ("hr-" in ("."+str(result.rows[0].base_figure))):
		var old: Dictionary = await database.query("SELECT figure FROM world_equipment_owned WHERE user_id=%d AND product_key='starter' AND slot='head' LIMIT 1" % uid)
		if old.has("error"): return await abort()
		if not old.rows.is_empty():
			for part in str(old.rows[0].figure).split("."):
				if part.begins_with("hr-"):
					if not await write("UPDATE world_equipment_state SET base_figure=%s WHERE user_id=%d" % [Mysql.sql_text((str(result.rows[0].base_figure)+"."+part).trim_prefix(".")),uid]): return await abort()
	var upgraded := await upgrade_starter(uid)
	if upgraded.has("error"): return await abort(str(upgraded.error))
	if native:
		var figure: Dictionary = await database.query("SELECT figure FROM world_equipment_state WHERE user_id=%d" % uid)
		if figure.has("error") or figure.rows.is_empty(): return await abort()
		if not await write("UPDATE users SET look=%s WHERE id=%d" % [Mysql.sql_text(figure.rows[0].figure),uid]): return await abort()
	var committed: Dictionary = await database.commit()
	return {"error":"database_unavailable"} if committed.has("error") else {}

func upgrade_starter(uid: int) -> Dictionary:
	var result: Dictionary = await database.query("SELECT starter_version,figure FROM world_equipment_state WHERE user_id=%d" % uid)
	if result.has("error") or result.rows.is_empty(): return {"error":"database_unavailable"}
	if int(result.rows[0].starter_version) >= 2: return {}
	var identity: Dictionary = await database.query("SELECT character_class FROM world_rpg_identity WHERE user_id=%d" % uid)
	if identity.has("error"): return {"error":"database_unavailable"}
	if identity.rows.is_empty() or identity.rows[0].character_class == null: return {}
	var base := traits(str(result.rows[0].figure),true)
	var items: Dictionary = await database.query("SELECT id,product_key,figure FROM world_equipment_owned WHERE user_id=%d" % uid)
	if items.has("error"): return {"error":"database_unavailable"}
	for item in items.rows:
		var figure := traits(str(item.figure),false)
		if not await write("UPDATE world_equipment_owned SET figure=%s,product_key=IF(product_key='starter','legacy-starter',product_key),equipped=IF(%d,0,equipped) WHERE id=%d AND user_id=%d" % [Mysql.sql_text(figure),1 if item.product_key == "starter" or figure.is_empty() else 0,int(item.id),uid]): return {"error":"database_unavailable"}
	var outfit := starter_outfit(str(identity.rows[0].character_class))
	for slot in outfit:
		var existing: Dictionary = await database.query("SELECT 1 FROM world_equipment_owned WHERE user_id=%d AND slot=%s AND equipped=1 LIMIT 1" % [uid,Mysql.sql_text(slot)])
		if existing.has("error"): return {"error":"database_unavailable"}
		if not await write("INSERT INTO world_equipment_owned(user_id,product_key,name,slot,category,figure,equipped) VALUES(%d,'starter',%s,%s,'casual',%s,%d)" % [uid,Mysql.sql_text(outfit[slot][0]),Mysql.sql_text(slot),Mysql.sql_text(outfit[slot][1]),1 if existing.rows.is_empty() else 0]): return {"error":"database_unavailable"}
	if not await write("UPDATE world_equipment_state SET base_figure=%s,starter_version=2 WHERE user_id=%d" % [Mysql.sql_text(base),uid]): return {"error":"database_unavailable"}
	return await save_figure(uid,base)

static func integer_json(value: Variant) -> Variant:
	if value is float and value == floorf(value): return int(value)
	if value is Array: return value.map(integer_json)
	if value is Dictionary:
		var out := {}
		for key in value: out[key] = integer_json(value[key])
		return out
	return value

func compose(figures: Array) -> Dictionary:
	var groups := {}; var out: Array[String] = []
	for figure in figures:
		for token in str(figure).split(".",false):
			var type := token.get_slice("-",0)
			if not groups.has(type): groups[type] = []
			if not groups[type].has(token): groups[type].append(token)
	for type in groups:
		var tokens: Array = groups[type]
		if type in ["hr","hd"]: tokens = [tokens.back()]
		if tokens.size() == 1: out.append(tokens[0]); continue
		var parts: Array = []; var colors: Array = []; var hidden: Array = []; var indices := {}
		for token in tokens:
			var bits := str(token).split("-"); var entry: Dictionary = sets.get(str(type)+"-"+bits[1],{})
			if entry.is_empty(): return {"error":"No se puede combinar esta prenda."}
			var offset := colors.size()
			colors.append_array(Array(bits).slice(2))
			for original in entry.parts:
				var part: Dictionary = original.duplicate(true); part["index"] = int(indices.get(part.type,0)); indices[part.type] = int(part.index)+1
				if part.colorable: part.colorindex = int(part.colorindex)+offset
				parts.append(part)
			for layer in entry.hiddenLayers:
				if not hidden.has(layer): hidden.append(layer)
		var definition := {"gender":"U","club":0,"colorable":not colors.is_empty(),"selectable":false,"preselectable":false,"sellable":false,"parts":parts,"hiddenLayers":hidden}
		var json := JSON.stringify(integer_json(definition),"",false)
		var signature := (str(type)+json).sha256_text()
		if not await write("INSERT IGNORE INTO world_equipment_composites(type,signature,definition) VALUES(%s,%s,%s)" % [Mysql.sql_text(type),Mysql.sql_text(signature),Mysql.sql_text(json)]): return {"error":"database_unavailable"}
		var registered: Dictionary = await database.query("SELECT id FROM world_equipment_composites WHERE signature=%s" % Mysql.sql_text(signature))
		if registered.has("error") or registered.rows.is_empty(): return {"error":"database_unavailable"}
		out.append(str(type)+"-"+str(int(registered.rows[0].id))+("-"+"-".join(colors) if not colors.is_empty() else ""))
	return {"figure":".".join(out)}

func save_figure(uid: int, base: String, native := false) -> Dictionary:
	var items: Dictionary = await database.query("SELECT figure FROM world_equipment_owned WHERE user_id=%d AND equipped=1 ORDER BY id" % uid)
	if items.has("error"): return {"error":"database_unavailable"}
	var figures: Array = [base]
	for item in items.rows: figures.append(item.figure)
	var composed := await compose(figures)
	if composed.has("error"): return composed
	var figure: String = composed.figure
	var types := Array(figure.split(".")).map(func(part):return str(part).get_slice("-",0))
	if not types.has("ch"): figure += ".ch-210-90"
	if not types.has("lg"): figure += ".lg-270-91"
	if not await write("UPDATE world_equipment_state SET figure=%s,revision=revision+1 WHERE user_id=%d" % [Mysql.sql_text(figure),uid]): return {"error":"database_unavailable"}
	if native:
		var changed: Dictionary = await database.query("UPDATE users SET look=%s WHERE id=%d AND online='0' AND disabled='0'" % [Mysql.sql_text(figure),uid])
		if changed.has("error"): return {"error":"database_unavailable"}
		# A repeated equip may legitimately leave the same look unchanged.
		var owner: Dictionary = await database.query("SELECT online,disabled FROM users WHERE id=%d" % uid)
		if owner.has("error") or owner.rows.is_empty(): return {"error":"database_unavailable"}
		if str(owner.rows[0].online) != "0" or str(owner.rows[0].disabled) != "0": return {"error":"account_owned_by_legacy_service"}
	return {}

func token(entry: Dictionary, color: Variant = null) -> Dictionary:
	if entry.get("type") == null or str(entry.type).is_empty(): return {"figure":""}
	var figure := str(entry.type)+"-"+str(int(entry.id))
	if not entry.colorable: return {"figure":figure}
	var colors: Array = []
	for palette in catalog.palettes:
		if int(palette.id) == int(entry.paletteId): colors = palette.colors.map(func(value):return int(value.id)); break
	if color == null and not colors.is_empty(): color = colors[0]
	if color == null or not colors.has(int(color)):
		var found: Dictionary = await database.query("SELECT 1 FROM world_equipment_colors WHERE id=%d AND palette_id=%d" % [int(color) if color != null else 0,int(entry.paletteId)])
		if found.has("error"): return {"error":"database_unavailable"}
		if found.rows.is_empty(): return {"error":"Color no válido."}
	var maximum := 1
	for part in entry.parts:
		if part.colorable: maximum = maxi(maximum,int(part.colorindex))
	return {"figure":figure+("-"+str(int(color))).repeat(maximum)}

func display_stats(uid: int, item: Dictionary) -> Dictionary:
	var json = item.display_stats
	if json == null or str(json).is_empty():
		var names: Array = ["Fuerza","Agilidad","Aguante","Intelecto","Espíritu"]
		for n in range(names.size()-1,0,-1):
			var index := rng.randi_range(0,n); var old = names[n]; names[n] = names[index]; names[index] = old
		var stats: Array = []
		for name in names.slice(0,3): stats.append({"name":name,"value":rng.randi_range(4,24)})
		var quality: String = "common" if str(item.product_key) in ["starter","legacy-starter"] else ["common","uncommon","rare","epic"][rng.randi_range(0,3)]
		json = JSON.stringify({"quality":quality,"armor":rng.randi_range(24,96),"stats":stats,"durability":rng.randi_range(30,90),"flavour":"Una pequeña pieza de tu próxima aventura.","cosmetic":true})
		if not await write("UPDATE world_equipment_owned SET display_stats=%s WHERE id=%d AND user_id=%d AND display_stats IS NULL" % [Mysql.sql_text(json),int(item.id),uid]): return {"error":"database_unavailable"}
		var saved: Dictionary = await database.query("SELECT display_stats FROM world_equipment_owned WHERE id=%d AND user_id=%d" % [int(item.id),uid])
		if saved.has("error") or saved.rows.is_empty(): return {"error":"database_unavailable"}
		json = saved.rows[0].display_stats
	var parsed = JSON.parse_string(str(json))
	return parsed if parsed is Dictionary else {"error":"invalid_equipment_stats"}

func state(uid: int, native := false) -> Dictionary:
	var seeded := await ensure_equipment(uid,native)
	if seeded.has("error"): return seeded
	var account := await user(uid)
	if account.has("error"): return account
	var result: Dictionary = await database.query("SELECT id,product_key,name,slot,category,figure,equipped,display_stats FROM world_equipment_owned WHERE user_id=%d AND (figure<>'' OR slot='ring') ORDER BY id" % uid)
	if result.has("error"): return {"error":"database_unavailable"}
	var items: Array = []
	for row in result.rows:
		var stats := await display_stats(uid,row)
		if stats.has("error"): return stats
		row.id = int(row.id); row.equipped = int(row.equipped) != 0; row.displayStats = stats; row.erase("display_stats"); items.append(row)
	var current: Dictionary = await database.query("SELECT figure,base_figure,revision FROM world_equipment_state WHERE user_id=%d" % uid)
	if current.has("error") or current.rows.is_empty(): return {"error":"database_unavailable"}
	return {"backend":"godot","items":items,"slots":catalog.slots,"figure":current.rows[0].figure,"baseFigure":current.rows[0].base_figure,"gender":account.gender,"credits":int(account.credits),"revision":int(current.rows[0].revision)}

func get_catalog(uid: int, filter: Dictionary) -> Dictionary:
	var account := await user(uid)
	if account.has("error"): return account
	var search := str(filter.get("q","")).left(80).to_lower(); var found: Array = []
	for product in catalog.products:
		if product.gender not in ["U",account.gender] or (not search.is_empty() and search not in str(product.name).to_lower()): continue
		if not str(filter.get("slot","")).is_empty() and product.slot != filter.slot: continue
		if not str(filter.get("category","")).is_empty() and product.category != filter.category: continue
		found.append(product)
	var complete := str(filter.get("all","")) == "1"
	var page := 0 if complete else clampi(int(filter.get("page",0)),0,500)
	var selected: Array = found if complete else found.slice(page*24,page*24+24)
	var entries: Array = []
	for original in selected:
		var product: Dictionary = original.duplicate(true); product.colors = []
		if not complete and product.colorable:
			for palette in catalog.palettes:
				if int(palette.id) == int(product.paletteId): product.colors = palette.colors.map(func(value):return {"id":int(value.id),"hex":value.hexCode}); break
		var piece := await token(product)
		if piece.has("error"): return piece
		product.figure = piece.figure; product.erase("parts"); product.erase("libraries"); entries.append(product)
	return {"backend":"godot","products":entries,"palettes":catalog.palettes if complete else [],"total":found.size(),"page":page,"pages":ceili(found.size()/24.0),"slots":catalog.slots,"credits":int(account.credits),"gender":account.gender}

func appearance_options(uid: int) -> Dictionary:
	var account := await user(uid)
	if account.has("error"): return account
	var result: Dictionary = await database.query("SELECT figure FROM world_equipment_state WHERE user_id=%d" % uid)
	if result.has("error"): return {"error":"database_unavailable"}
	var current: String = account.look if result.rows.is_empty() else result.rows[0].figure
	var source: Array = appearance_data.entries.duplicate(true); var entries: Array = []; var counts := {}
	for part in current.split("."):
		var bits := part.split("-"); var key: String = bits[0]+"-"+(bits[1] if bits.size() > 1 else "")
		if bits[0] in ["hr","hd"] and sets.has(key) and not source.any(func(entry):return entry.type == bits[0] and int(entry.id) == int(bits[1])):
			var entry: Dictionary = sets[key].duplicate(true); entry.available = true; source.push_front(entry)
	for original in source:
		if original.gender not in ["U",account.gender]: continue
		var entry: Dictionary = original.duplicate(true); var piece := await token(entry)
		if piece.has("error"): return piece
		counts[entry.type] = int(counts.get(entry.type,0))+1
		entry.figure = piece.figure; entry.name = ("Cabello" if entry.type == "hr" else "Rostro")+" · "+str(counts[entry.type])
		for key in ["parts","libraries","hiddenLayers"]: entry.erase(key)
		entries.append(entry)
	return {"backend":"godot","entries":entries,"palettes":appearance_data.palettes}

func change_appearance(uid: int, input: Dictionary, native := false) -> Dictionary:
	for key in input:
		if key not in ["hair","hairColor","face","skinColor"]: return {"error":"Solo puedes cambiar cabello, rostro y piel."}
	var seeded := await ensure_equipment(uid,native)
	if seeded.has("error"): return seeded
	var account := await user(uid)
	if account.has("error"): return account
	var result: Dictionary = await database.query("SELECT figure FROM world_equipment_state WHERE user_id=%d" % uid)
	if result.has("error") or result.rows.is_empty(): return {"error":"database_unavailable"}
	var current: Array = Array(str(result.rows[0].figure).split(".")); var base: Array[String] = []
	for type in ["hr","hd"]:
		var keys: Array = ["hair","hairColor"] if type == "hr" else ["face","skinColor"]
		var entry: Dictionary = sets.get(type+"-"+str(int(input.get(keys[0],0))),{})
		if entry.is_empty() or entry.gender not in ["U",account.gender]: return {"error":"Rasgo no disponible."}
		var prefix: String = type+"-"+str(int(entry.id))
		if not entry.available and not current.any(func(part):return str(part) == prefix or str(part).begins_with(prefix+"-")): return {"error":"Rasgo no disponible."}
		var piece := await token(entry,input.get(keys[1]))
		if piece.has("error"): return piece
		base.append(piece.figure)
	var started: Dictionary = await database.begin()
	if started.has("error"): return {"error":"database_unavailable"}
	account = await user(uid,true)
	if account.has("error"): return await abort()
	if not await write("UPDATE world_equipment_state SET base_figure=%s WHERE user_id=%d" % [Mysql.sql_text(".".join(base)),uid]): return await abort()
	var saved := await save_figure(uid,".".join(base),native)
	if saved.has("error"): return await abort(str(saved.error))
	var committed: Dictionary = await database.commit()
	return {"error":"database_unavailable"} if committed.has("error") else await state(uid,native)

func equip(uid: int, id: int, slot: String, remove: bool, native := false) -> Dictionary:
	if not catalog.slots.has(slot): return {"error":"Recuadro no válido."}
	var seeded := await ensure_equipment(uid,native)
	if seeded.has("error"): return seeded
	var started: Dictionary = await database.begin()
	if started.has("error"): return {"error":"database_unavailable"}
	var account := await user(uid,true)
	if account.has("error"): return await abort()
	var result: Dictionary = await database.query("SELECT slot,figure FROM world_equipment_owned WHERE id=%d AND user_id=%d FOR UPDATE" % [id,uid])
	if result.has("error"): return await abort()
	if result.rows.is_empty() or result.rows[0].slot != slot or (result.rows[0].figure == "" and slot != "ring"): return await abort("Ese objeto no te pertenece o no corresponde a este recuadro.")
	if not await write("UPDATE world_equipment_owned SET equipped=0 WHERE user_id=%d AND slot=%s" % [uid,Mysql.sql_text(slot)]): return await abort()
	if not remove and not await write("UPDATE world_equipment_owned SET equipped=1 WHERE id=%d AND user_id=%d" % [id,uid]): return await abort()
	var current: Dictionary = await database.query("SELECT base_figure FROM world_equipment_state WHERE user_id=%d" % uid)
	if current.has("error") or current.rows.is_empty(): return await abort()
	var saved := await save_figure(uid,str(current.rows[0].base_figure),native)
	if saved.has("error"): return await abort(str(saved.error))
	var committed: Dictionary = await database.commit()
	return {"error":"database_unavailable"} if committed.has("error") else await state(uid,native)

func buy(uid: int, params: Dictionary) -> Dictionary:
	var seeded := await ensure_equipment(uid)
	if seeded.has("error"): return seeded
	var product: Dictionary = products.get(str(params.get("key","")),{})
	if product.is_empty(): return {"error":"Prenda no disponible."}
	var account := await user(uid)
	if account.has("error"): return account
	if product.gender not in ["U",account.gender]: return {"error":"Esta prenda no es compatible con tu personaje."}
	var request := str(params.get("request","")); var pattern := RegEx.new(); pattern.compile("^[a-zA-Z0-9-]{16,80}$")
	if pattern.search(request) == null: return {"error":"Solicitud de compra inválida."}
	var pending: Dictionary = await database.query("SELECT COUNT(*) AS total FROM world_equipment_purchases WHERE user_id=%d AND status='pending'" % uid)
	if pending.has("error"): return {"error":"database_unavailable"}
	if int(pending.rows[0].total) > 3: return {"error":"Espera a que termine la compra anterior."}
	var color = params.get("color")
	if params.has("hex") and product.colorable:
		var hex := str(params.hex).trim_prefix("#").to_upper(); pattern.compile("^[0-9A-F]{6}$")
		if pattern.search(hex) == null: return {"error":"Color no válido."}
		if not await write("INSERT IGNORE INTO world_equipment_colors(palette_id,hex) VALUES(%d,%s)" % [int(product.paletteId),Mysql.sql_text(hex)]): return {"error":"database_unavailable"}
		var saved_color: Dictionary = await database.query("SELECT id FROM world_equipment_colors WHERE palette_id=%d AND hex=%s" % [int(product.paletteId),Mysql.sql_text(hex)])
		if saved_color.has("error") or saved_color.rows.is_empty(): return {"error":"database_unavailable"}
		color = int(saved_color.rows[0].id)
	var piece := await token(product,color)
	if piece.has("error"): return piece
	if not await write("INSERT IGNORE INTO world_equipment_purchases(user_id,product_key,figure,request_key) VALUES(%d,%s,%s,%s)" % [uid,Mysql.sql_text(product.key),Mysql.sql_text(piece.figure),Mysql.sql_text(request)]): return {"error":"database_unavailable"}
	for n in range(30):
		var status: Dictionary = await database.query("SELECT status,message FROM world_equipment_purchases WHERE user_id=%d AND request_key=%s" % [uid,Mysql.sql_text(request)])
		if status.has("error") or status.rows.is_empty(): return {"error":"database_unavailable"}
		if str(status.rows[0].status) != "pending": return await state(uid) if status.rows[0].status == "done" else {"error":status.rows[0].message}
		await tree.create_timer(.1).timeout
	return {"backend":"godot","pending":true,"request":request}

func definitions() -> Dictionary:
	var composite: Dictionary = await database.query("SELECT id,type,definition FROM world_equipment_composites ORDER BY id")
	var colors: Dictionary = await database.query("SELECT id,palette_id,hex FROM world_equipment_colors")
	if composite.has("error") or colors.has("error"): return {"error":"database_unavailable"}
	var types := {}; var palettes := {}
	for row in composite.rows:
		var definition = JSON.parse_string(str(row.definition))
		if not definition is Dictionary: return {"error":"invalid_equipment_definition"}
		definition.id = int(row.id)
		if not types.has(row.type): types[row.type] = []
		types[row.type].append(definition)
	for row in colors.rows:
		var id := int(row.palette_id)
		if not palettes.has(id): palettes[id] = []
		palettes[id].append({"id":int(row.id),"index":int(row.id),"club":0,"selectable":true,"hexCode":row.hex})
	var type_list: Array = []; var palette_list: Array = []
	for type in types: type_list.append({"type":type,"sets":types[type]})
	for id in palettes: palette_list.append({"id":id,"colors":palettes[id]})
	return {"backend":"godot","palettes":palette_list,"setTypes":type_list}

func execute(uid: int, method: String, params: Dictionary, native := false) -> Dictionary:
	if params.has("page") and not params.page is String and not ((params.page is int or params.page is float) and is_finite(float(params.page))): return {"error":"invalid_parameters"}
	if params.has("all") and not params.all is String and not params.all is int and not params.all is float: return {"error":"invalid_parameters"}
	for key in ["id","color"]:
		if params.has(key) and not valid_number(params[key],key == "id"): return {"error":"invalid_parameters"}
	for key in ["key","request","slot","q","category","hex"]:
		if params.has(key) and not params[key] is String: return {"error":"invalid_parameters"}
	match method:
		"equipment.state": return await state(uid,native)
		"equipment.catalog": return await get_catalog(uid,params)
		"equipment.appearance-options": return await appearance_options(uid)
		"equipment.appearance":
			if not params.get("traits") is Dictionary: return {"error":"invalid_parameters"}
			for value in params.traits.values():
				if not valid_number(value,true): return {"error":"invalid_parameters"}
			return await change_appearance(uid,params.traits,native)
		"equipment.equip", "equipment.unequip": return await equip(uid,int(params.get("id",0)),str(params.get("slot","")),method == "equipment.unequip",native)
		"equipment.buy": return await buy(uid,params)
		"equipment.definitions": return await definitions()
	return {"error":"unknown_method"}

static func valid_number(value: Variant, allow_zero := false) -> bool:
	return (value is int or value is float) and is_finite(float(value)) and float(value) == floorf(float(value)) and float(value) >= (0 if allow_zero else 1) and float(value) <= 9007199254740991.0
