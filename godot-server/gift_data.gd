extends RefCounted
## Original InteractionGift tab layout and public MapData. Hidden contents and
## an anonymous sender remain exclusively in SQL; public furniture is sanitized.
const Text = preload("res://room_text.gd")
const Furniture = preload("res://room_furniture.gd")
static func parse(raw: String) -> Dictionary:
	var fields := raw.split("\t",true)
	if fields.size() < 5 or not Furniture.java_integer(fields[0]):return {"error":"gift_data_invalid"}
	var count := int(fields[0])
	if count < 0 or count > 1000 or fields.size() < count+5:return {"error":"gift_data_invalid"}
	for index in [count+1,count+2]:
		if not Furniture.java_integer(fields[index]):return {"error":"gift_data_invalid"}
	var ids: Array = []
	for index in range(1,count+1):
		if not Furniture.java_integer(fields[index]) or int(fields[index]) < 0:return {"error":"gift_data_invalid"}
		if int(fields[index]) > 0 and not ids.has(int(fields[index])):ids.append(int(fields[index]))
	var show_sender := fields[count+3].nocasecmp_to("1") == 0
	return {"items":ids,"shape":int(fields[count+1]),"ribbon":int(fields[count+2]),"showSender":show_sender,"message":fields[count+4],"sender":fields[count+5] if show_sender and fields.size() >= count+7 else "","figure":fields[count+6] if show_sender and fields.size() >= count+7 else ""}
static func encode(ids: Array,shape: int,ribbon: int,show_sender: bool,message: String,sender: Dictionary) -> String:
	var fields: PackedStringArray = [str(ids.size())]
	for id in ids:fields.append(str(int(id)))
	fields.append_array([str(shape),str(ribbon),"1" if show_sender else "0",message.replace("\t",""),str(sender.get("username","")),str(sender.get("look",""))])
	return Text.java_cut("\t".join(fields),1000)
static func view(item: Dictionary,exploding := false) -> Dictionary:
	var result := item.duplicate(true);var parsed := parse(str(item.get("extra_data","")))
	var state := "1" if exploding else "0"
	if parsed.has("error"):
		result.gift_error = parsed.error;parsed = {"shape":0,"ribbon":0,"message":"No se pudieron leer los datos de este regalo. Se conserva el objeto.","sender":"","figure":""}
	result.extra_data = state;result.extras = int(parsed.shape)*1000+int(parsed.ribbon)
	result.object_data = {"type":1,"values":{"EXTRA_PARAM":"","MESSAGE":str(parsed.message),"PURCHASER_NAME":str(parsed.sender),"PURCHASER_FIGURE":str(parsed.figure),"PRODUCT_CODE":"","state":state}}
	return result
