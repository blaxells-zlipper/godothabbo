extends "res://scripts/furniture.gd"
var is_wall := true
var wall_position := ""
var photo_plane: Polygon2D

static func location(value: String, heights: Dictionary, wall_height := 3.6) -> Vector3:
	var fields := value.split(" ",false)
	if fields.size() < 3: return Vector3.ZERO
	var wall := fields[0].trim_prefix(":w=").split(",")
	var local := fields[1].trim_prefix("l=").split(",")
	if wall.size() < 2 or local.size() < 2: return Vector3.ZERO
	var x := float(wall[0])
	var y := float(wall[1])
	var lx := float(local[0])
	var ly := float(local[1])
	var z := float(heights.get(Vector2i(int(x),int(y)),-wall_height))
	if fields[2] == "r": return Vector3(x+lx/32-.5,y+.5,z-(ly-lx/2)/32)
	return Vector3(x+.5,y+(32-lx)/32-.5,z-(ly-(32-lx)/2)/32)

func configure_wall(bank, item: Dictionary, heights: Dictionary, wall_height: float) -> void:
	wall_position = item.get("wall_position","")
	var point := location(wall_position,heights,wall_height)
	var data_item := item.duplicate()
	data_item.merge({"x":point.x,"y":point.y,"z":point.z,"rot":4 if wall_position.ends_with("r") else 2},true)
	configure(bank,data_item)

func show_camera_photo(texture: Texture2D) -> void:
	if backend_item_name!="external_image_wallitem_poster_small" or layer_sprites.is_empty():return
	var frame: Sprite2D = layer_sprites[0]
	if not is_instance_valid(photo_plane):
		photo_plane=Polygon2D.new()
		photo_plane.z_as_relative=false
		photo_plane.texture_filter=CanvasItem.TEXTURE_FILTER_LINEAR
		add_child(photo_plane)
	photo_plane.position=frame.position
	photo_plane.z_index=mini(4095,frame.z_index+1)
	photo_plane.polygon=PackedVector2Array([Vector2(2,9),Vector2(14,3),Vector2(14,16),Vector2(2,22)] if direction==2 else [Vector2(2,3),Vector2(14,9),Vector2(14,22),Vector2(2,16)])
	var size := texture.get_size()
	photo_plane.uv=PackedVector2Array([Vector2.ZERO,Vector2(size.x,0),size,Vector2(0,size.y)])
	photo_plane.texture=texture
