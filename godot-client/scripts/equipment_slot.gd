extends Button
var equipment
var item: Dictionary = {}
var slot := ""
var bag := false

func _get_drag_data(_point: Vector2):
	if item.is_empty() or equipment.busy: return null
	equipment.select_item(int(item.id))
	var image := get_node_or_null("ItemArt") as TextureRect
	var preview := TextureRect.new()
	preview.texture = image.texture if image != null else icon
	preview.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	preview.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	preview.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	preview.size = Vector2(42,42)
	set_drag_preview(preview)
	return {"equipment_id":int(item.id),"slot":str(item.slot),"equipped":item.get("equipped",false)}

func _can_drop_data(_point: Vector2, data) -> bool:
	return not equipment.busy and data is Dictionary and data.has("equipment_id") and ((bag and data.get("equipped",false)) or (not bag and str(data.get("slot","")) == slot))

func _drop_data(_point: Vector2, data) -> void:
	equipment.change(int(data.equipment_id),str(data.slot),not bag)
