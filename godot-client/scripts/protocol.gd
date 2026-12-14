extends RefCounted
## Habbo/Nitro binary packet format: BE length (4), header (2), typed fields.
var stream := StreamPeerBuffer.new()
var valid := true
var last_object_data: Dictionary = {}

func _init(bytes := PackedByteArray()) -> void:
	stream.big_endian = true
	stream.data_array = bytes

func remaining() -> int:
	return stream.get_size() - stream.get_position()

func i() -> int:
	if remaining() < 4:
		valid = false
		return 0
	return stream.get_32()

func short() -> int:
	if remaining() < 2:
		valid = false
		return 0
	return stream.get_u16()

func boolean() -> bool:
	if remaining() < 1:
		valid = false
		return false
	return stream.get_u8() != 0

func s() -> String:
	var size := short()
	if size > remaining():
		valid = false
		return ""
	return stream.get_data(size)[1].get_string_from_utf8()

func count(maximum := 20000) -> int:
	var value := i()
	if value < 0 or value > maximum:
		valid = false
		return 0
	return value

func wired(kind: String) -> Dictionary:
	var value := {"kind":kind,"selection_enabled":boolean(),"limit":i(),"items":[]}
	for n in range(count(1000)): value.items.append(i())
	value.sprite_id = i(); value.id = i(); value.text = s(); value.params = []
	for n in range(count(100)): value.params.append(i())
	value.selection = i(); value.code = i(); value.delay = 0
	if kind == "action": value.delay = i()
	if kind != "condition":
		value.conflicts = []
		for n in range(count(1000)): value.conflicts.append(i())
	return value

func bot() -> Dictionary:
	return {"id":i(),"name":s(),"motto":s(),"gender":s(),"figure":s()}

func pet() -> Dictionary:
	var value := {"id":i(),"name":s()}
	value.merge(pet_figure()); value.level = i()
	return value

func pet_figure() -> Dictionary:
	var value := {"species":i(),"palette":i(),"color":s(),"breed":i()}
	var total := count(30)
	var figure: PackedStringArray = [str(value.species),str(value.palette),value.color,str(total)]
	for n in range(total*3): figure.append(str(i()))
	value.figure = " ".join(figure)
	return value

func pet_info() -> Dictionary:
	var value := {"id":i(),"name":s()}
	for key in ["level","max_level","experience","next_level","energy","max_energy","happiness","max_happiness","respect","owner_id","age"]: value[key] = i()
	value.owner_name = s(); value.rarity = i(); value.saddle = boolean(); value.rider = boolean()
	value.skills = []
	for n in range(count(500)): value.skills.append(i())
	value.public_riding = i()
	for key in ["breedable","grown","dead"]: value[key] = boolean()
	for key in ["unknown_rarity","max_life","remaining_life","remaining_growth"]: value[key] = i()
	value.public_breeding = boolean()
	return value

func friend() -> Dictionary:
	var data := {"id":i(),"name":s(),"gender":i(),"online":boolean(),"following":boolean(),"figure":s(),"category":i(),"motto":s(),"real_name":s(),"last_access":s()}
	boolean(); boolean(); boolean(); short()
	return data

func inventory_item(trade := false) -> Dictionary:
	var data := {"id":i(),"type":s(),"ref":i(),"sprite_id":i(),"category":i()}
	# Incremental inventory packets use negative client IDs for floor items;
	# placement, gifts and trade commands address their positive item reference.
	data.id = absi(int(data.ref)) if int(data.ref) != 0 else absi(int(data.id))
	if trade: data["groupable"] = boolean()
	data["extra_data"] = object_data()
	data["object_data"] = last_object_data.duplicate(true)
	if trade:
		i(); i(); i()
		if data.type.to_upper() == "S": i()
		data["tradable"] = true
	else:
		data["recyclable"] = boolean()
		data["tradable"] = boolean()
		data["groupable"] = boolean()
		data["sellable"] = boolean()
		data["expiration"] = i()
		boolean()
		data["room"] = i()
		if data.type.to_upper() == "S": s(); i()
	return data

func room_data() -> Dictionary:
	var data := {"id":i(),"name":s(),"owner_id":i(),"owner":s(),"door":i(),"users":i(),"capacity":i(),"description":s(),"trade":i(),"score":i(),"ranking":i(),"category":i()}
	for n in range(count(100)): s()
	var flags := i()
	if flags & 1: s()
	if flags & 2: i(); s(); s()
	if flags & 4: s(); s(); i()
	return data

func catalog_node(depth := 0) -> Dictionary:
	if depth > 30:
		valid = false
		return {}
	var data := {"visible":boolean(),"icon":i(),"id":i(),"code":s(),"name":s(),"children":[]}
	for n in range(count(5000)): i()
	for n in range(count(5000)): data.children.append(catalog_node(depth+1))
	return data

func catalog_offer() -> Dictionary:
	var data := {"id":i(),"name":s(),"rent":boolean(),"credits":i(),"points":i(),"currency":i(),"giftable":boolean(),"products":[]}
	for n in range(count(500)):
		var product := {"type":s()}
		if product.type == "b": product["extra"] = s()
		else:
			product.merge({"sprite_id":i(),"extra":s(),"quantity":i(),"limited":boolean()})
			if product.limited: i(); i()
		data.products.append(product)
	i(); boolean(); boolean(); s()
	return data

func room_settings() -> Dictionary:
	var data := {"id":i(),"name":s(),"description":s(),"door":i(),"category":i(),"capacity":i(),"capacity_limit":i(),"tags":[]}
	for n in range(count(100)): data.tags.append(s())
	data["trade"] = i()
	for key in ["pets","food","walkthrough","hide_walls"]: data[key] = i() == 1
	data["wall_thickness"] = i(); data["floor_thickness"] = i()
	data["chat"] = [i(),i(),i(),i(),i()]
	boolean()
	data["moderation"] = [i(),i(),i()]
	return data

static func encode(header: int, fields: Array) -> PackedByteArray:
	var body := StreamPeerBuffer.new()
	body.big_endian = true
	body.put_u16(header)
	for field in fields:
		if field is String:
			var bytes: PackedByteArray = field.to_utf8_buffer()
			body.put_u16(bytes.size())
			body.put_data(bytes)
		elif field is bool:
			body.put_u8(1 if field else 0)
		else:
			body.put_32(int(field))
	var packet := StreamPeerBuffer.new()
	packet.big_endian = true
	packet.put_u32(body.get_size())
	packet.put_data(body.data_array)
	return packet.data_array

func object_data() -> String:
	var flags := i()
	var state := "0"
	last_object_data = {"type":flags & 255,"values":{}}
	match flags & 255:
		0:
			state = s()
		1:
			for n in range(count(500)):
				var key := s()
				var value := s()
				last_object_data.values[key] = value
				if key == "state": state = value
		2:
			for n in range(count(500)):
				var value := s()
				if n == 0: state = value
		3:
			state = s()
			last_object_data["result"] = i()
		4:
			pass
		5:
			for n in range(count(500)):
				var value := i()
				if n == 0: state = str(value)
		6:
			state = s()
			i(); i(); i()
			for n in range(count(500)):
				i()
				for m in range(count(100)): s()
		7:
			state = s()
			i(); i()
		_:
			valid = false
	if flags & 256:
		i(); i()
	return state

func floor_item() -> Dictionary:
	var item := {"id":i(),"sprite_id":i(),"x":i(),"y":i(),"rot":i(),"z":s().to_float(),"stack_height":s().to_float()}
	item["extras"] = i()
	item["extra_data"] = object_data()
	item["object_data"] = last_object_data.duplicate(true)
	i(); i()
	item["owner_id"] = i()
	if item.sprite_id < 0:
		item["item_name"] = s()
	return item

func wall_item() -> Dictionary:
	return {"id":s().to_int(),"sprite_id":i(),"wall_position":s(),"extra_data":s(),"expiration":i(),"usage":i(),"owner_id":i(),"type":"I"}

func units() -> Array:
	var result: Array = []
	for n in range(count(2000)):
		var unit := {"id":i(),"name":s(),"motto":s(),"figure":s(),"index":i(),"x":i(),"y":i(),"z":s().to_float(),"direction":i(),"type":i()}
		match unit.type:
			1:
				unit["gender"] = s()
				i(); i(); s(); s(); i(); boolean()
			2:
				unit["species"] = i()
				unit.owner_id = i(); unit.owner_name = s(); unit.rarity = i()
				unit.saddle = boolean(); unit.riding = boolean()
				for k in range(4): boolean()
				i(); s()
			3:
				unit["gender"] = "M"
			4:
				unit["gender"] = s()
				unit.owner_id = i(); unit.owner_name = s(); unit.skills = []
				for k in range(count(100)): unit.skills.append(short())
			_:
				valid = false
		result.append(unit)
	return result if valid else []
