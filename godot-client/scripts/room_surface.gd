extends Node2D
## Native isometric floor and back walls using the original room texture atlas.
var game
var materials: Dictionary = {}
var floor_id := "default":
	set(value):
		if floor_id==value:return
		floor_id = value;invalidate_material("floor",value)
var wall_id := "default":
	set(value):
		if wall_id==value:return
		wall_id = value;invalidate_material("wall",value)
var landscape_id := "default":
	set(value):
		if landscape_id==value:return
		landscape_id = value;invalidate_material("landscape",value)
var hide_walls := false
var wall_height := 3.6
var walls: Array = []
var revision := 0
var built_revision := -1
var floor_mesh: ArrayMesh
var flat_window := Rect2i()
var cursor := Node2D.new()

func _ready() -> void:
	cursor.z_index = 1
	add_child(cursor)
	cursor.draw.connect(draw_cursor)

func draw_cursor() -> void:
	if game == null or not game.heights.has(game.hover):return
	var point: Vector2 = game.iso(Vector3(game.hover.x,game.hover.y,game.heights[game.hover]))
	cursor.draw_polyline(PackedVector2Array([point+Vector2(0,-16),point+Vector2(32,0),point+Vector2(0,16),point+Vector2(-32,0),point+Vector2(0,-16)]),Color("ffe293"),2)

func invalidate_material(kind: String,id: String) -> void:
	materials.erase(kind+":"+id);queue_redraw()

static func entries(value: Variant) -> Array:return value if value is Array else []

static func layer_data(source: Dictionary,kind: String,id: String) -> Array:
	var legacy := "floors" if kind=="floor" else ("walls" if kind=="wall" else "landscapes")
	for entry in entries(source.get("planes",source.get(legacy,[]))):
		if not entry is Dictionary or str(entry.get("id",""))!=id:continue
		for visual in entries(entry.get("visualizations",entry.get("animatedVisualization",[]))):
			if not visual is Dictionary or int(visual.get("size",0))!=64:continue
			var layers := entries(visual.get("allLayers",visual.get("layers",[])))
			if not layers.is_empty():return layers
	return []

func material_texture(source: Dictionary,material_id: String) -> Dictionary:
	for entry in entries(source.get("materials",[])):
		if not entry is Dictionary or str(entry.get("id",""))!=material_id:continue
		for matrix in entries(entry.get("matrices",[])):
			if not matrix is Dictionary:continue
			for column in entries(matrix.get("columns",[])):
				if not column is Dictionary:continue
				for cell in entries(column.get("cells",[])):
					if not cell is Dictionary:continue
					var texture_id := str(cell.get("textureId",""))
					for texture in entries(source.get("textures",[])):
						if not texture is Dictionary or str(texture.get("id",""))!=texture_id:continue
						for bitmap in entries(texture.get("bitmaps",[])):
							if not bitmap is Dictionary:continue
							var asset_name := str(bitmap.get("assetName",""))
							if asset_name.is_empty():continue
							var sprite: Dictionary = game.bank.sprite("room","room",asset_name)
							if sprite.is_empty() or sprite.get("texture")==null:continue
							var image: Image = sprite.texture.get_image()
							if image==null or image.is_empty():continue
							if bool(sprite.get("flip",false)):image.flip_x()
							return {"texture":ImageTexture.create_from_image(image),"textureId":texture_id,"assetName":asset_name}
	return {}

func material(kind: String,id: String) -> Dictionary:
	var key := kind+":"+id
	if materials.has(key):return materials[key]
	var result := {"texture":null,"color":Color.WHITE,"planeId":id,"materialId":"","textureId":"","assetName":"","layers":[]}
	if game==null or kind not in ["floor","wall","landscape"]:return result
	var data: Dictionary = game.bank.bundle("room","room").get("data",{})
	# Bundled Nitro retains roomVisualization/planes/allLayers. The installed
	# expanded room retains the older root-level floors/walls/layers shape.
	var visual: Dictionary = data.get("roomVisualization",data)
	var source: Dictionary = visual.get(kind+"Data",{})
	var layers := layer_data(source,kind,id)
	if layers.is_empty() and id!="default":
		var fallback := material(kind,"default").duplicate(true);materials[key] = fallback;return fallback
	if not layers.is_empty():
		var selected: Dictionary = layers[0]
		result.layers = layers.duplicate(true);result.materialId = str(selected.get("materialId",""))
		result.color = Color.hex(((int(selected.get("color",16777215))&0xffffff)<<8)|255)
		result.merge(material_texture(source,str(result.materialId)),true)
	materials[key] = result;return result

func plane(points: PackedVector2Array, mat: Dictionary, shade := 1.0) -> void:
	var color: Color = mat.color*Color(shade,shade,shade,1)
	var colors := PackedColorArray([color,color,color,color])
	if mat.texture != null:
		draw_polygon(points,colors,PackedVector2Array([Vector2(0,0),Vector2(1,0),Vector2(1,1),Vector2(0,1)]),mat.texture)
	else: draw_colored_polygon(points,color)

func build_floor_mesh() -> void:
	var vertices := PackedVector3Array()
	var uvs := PackedVector2Array()
	var indices := PackedInt32Array()
	var points: Array = game.heights.keys()
	points.sort_custom(func(a,b):return a.x+a.y < b.x+b.y)
	for point in points:
		var pos: Vector2 = game.iso(Vector3(point.x,point.y,game.heights[point]))
		var start := vertices.size()
		for offset in [Vector2(0,-16),Vector2(32,0),Vector2(0,16),Vector2(-32,0)]: vertices.append(Vector3(pos.x+offset.x,pos.y+offset.y,0))
		uvs.append_array(PackedVector2Array([Vector2(0,0),Vector2(1,0),Vector2(1,1),Vector2(0,1)]))
		indices.append_array(PackedInt32Array([start,start+1,start+2,start,start+2,start+3]))
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_INDEX] = indices
	floor_mesh = ArrayMesh.new()
	floor_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES,arrays)
	built_revision = revision

func _draw() -> void:
	if game == null or game.heights.is_empty(): return
	walls.clear()
	var floor_mat := material("floor",floor_id)
	if flat_window.has_area():
		# Streamed terrain is a flat rectangle. Repeat the original tile material
		# across one quad instead of rebuilding 9,216 separate tile faces.
		texture_repeat = CanvasItem.TEXTURE_REPEAT_ENABLED
		var corner: Vector2 = game.iso(Vector3(flat_window.position.x,flat_window.position.y,0))+Vector2(0,-16)
		var across := Vector2(32,16)*flat_window.size.x
		var down := Vector2(-32,16)*flat_window.size.y
		var corners := PackedVector2Array([corner,corner+across,corner+across+down,corner+down])
		var color: Color = floor_mat.color
		var uv := PackedVector2Array([Vector2.ZERO,Vector2(flat_window.size.x,0),Vector2(flat_window.size),Vector2(0,flat_window.size.y)])
		if floor_mat.texture == null:draw_colored_polygon(corners,color)
		else:draw_polygon(corners,PackedColorArray([color,color,color,color]),uv,floor_mat.texture)
		cursor.queue_redraw()
		return
	texture_repeat = CanvasItem.TEXTURE_REPEAT_DISABLED
	if built_revision != revision: build_floor_mesh()
	if not game.bank.outdoor:
		var wall_mat := material("wall",wall_id)
		for point in game.heights:
			var height: float = game.heights[point]
			var pos: Vector2 = game.iso(Vector3(point.x,point.y,height))
			var top := pos+Vector2(0,-16)
			var right := pos+Vector2(32,0)
			var bottom := pos+Vector2(0,16)
			var left := pos+Vector2(-32,0)
			if not hide_walls:
				for edge in [[Vector2i(-1,0),left,top,"l"],[Vector2i(0,-1),top,right,"r"]]:
					if game.heights.has(point+edge[0]): continue
					var a: Vector2 = edge[1]
					var b: Vector2 = edge[2]
					var poly := PackedVector2Array([a-Vector2(0,wall_height*32),b-Vector2(0,wall_height*32),b,a])
					plane(poly,wall_mat,.75 if edge[3] == "l" else 1.0)
					draw_polyline(PackedVector2Array([a,a-Vector2(0,wall_height*32),b-Vector2(0,wall_height*32)]),Color("343638"),2)
					walls.append({"polygon":poly,"tile":point,"side":edge[3],"a":a,"b":b})
			for edge in [[Vector2i(1,0),right,bottom],[Vector2i(0,1),bottom,left]]:
				if game.heights.has(point+edge[0]): continue
				var a: Vector2 = edge[1]
				var b: Vector2 = edge[2]
				draw_colored_polygon(PackedVector2Array([a,b,b+Vector2(0,8),a+Vector2(0,8)]),Color("706c68"))
	draw_mesh(floor_mesh,floor_mat.texture,Transform2D.IDENTITY,floor_mat.color)
	cursor.queue_redraw()

func wall_location_at(point: Vector2) -> String:
	for wall in walls:
		if not Geometry2D.is_point_in_polygon(point,wall.polygon): continue
		var u := clampf((point.x-wall.a.x)/32,0,1)
		var lx := roundi(u*32)
		var floor_y: float = lerpf(wall.a.y,wall.b.y,u)
		var tile: Vector2i = wall.tile
		var height: float = game.heights.get(tile,0)
		var z := height+(floor_y-point.y)/32
		var base := -wall_height
		var width := tile.x-1 if wall.side == "l" else tile.x
		var length := tile.y if wall.side == "l" else tile.y-1
		var ly := roundi((base-z)*32+((32-lx)/2.0 if wall.side == "l" else lx/2.0))
		return ":w=%d,%d l=%d,%d %s" % [width,length,lx,ly,wall.side]
	return ""
