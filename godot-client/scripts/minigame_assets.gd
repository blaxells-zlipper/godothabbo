extends RefCounted
## Source atlases and avatar layers shared by the three native game windows.
const Assets = preload("res://scripts/nitro_assets.gd")
const Avatar = preload("res://scripts/avatar.gd")
var game
var directory := ""
var manifest: Dictionary = {}
var textures: Dictionary = {}
var avatars: Dictionary = {}
var atlas: Texture2D
var necks: Dictionary = {}

static func asset_directory(kind: String) -> String:
	return Assets.external("res://../Pack Habboworld/nitro.habboworld.be/assets/"+kind)

static func can_load(kind: String) -> bool:
	var directory_path := asset_directory(kind)
	var data: Variant = Assets.json_file(directory_path.path_join("manifest.json"))
	if kind == "snowstorm":return data is Dictionary and data.has("snst_tree1") and FileAccess.file_exists(directory_path.path_join("snst_tree1.png"))
	return data is Dictionary and data.get("atlas") is String and FileAccess.file_exists(directory_path.path_join(str(data.atlas)))

func configure(owner_game, kind: String) -> void:
	release()
	game = owner_game
	directory = asset_directory(kind)
	var parsed = Assets.json_file(directory.path_join("manifest.json"))
	manifest = parsed if parsed is Dictionary else {}
	if manifest.has("atlas"): atlas = image(str(manifest.atlas))

func image(file: String) -> Texture2D:
	if textures.has(file): return textures[file]
	var path := directory.path_join(file)
	if not FileAccess.file_exists(path): return null
	var bitmap := Image.load_from_file(path)
	if bitmap == null or bitmap.is_empty(): return null
	var texture := ImageTexture.create_from_image(bitmap)
	textures[file] = texture
	return texture

func sprite(name: String) -> Dictionary:
	if atlas == null:return {}
	var flip := false
	if not manifest.get("images",{}).has(name):
		var alias: Array = manifest.get("aliases",{}).get(name,[])
		if alias.is_empty(): return {}
		name = alias[0]; flip = bool(alias[1])
	if textures.has("sprite:"+name):
		var cached: Dictionary = textures["sprite:"+name].duplicate()
		cached.flip = flip
		return cached
	var info: Dictionary = manifest.images[name]
	var area: Array = info.atlas
	var texture := AtlasTexture.new()
	texture.atlas = atlas
	texture.region = Rect2(area[0],area[1],area[2],area[3])
	var reg: Array = info.get("reg",[0,0])
	var result := {"texture":texture,"reg":Vector2(reg[0],reg[1]),"size":Vector2(info.width,info.height),"flip":flip}
	textures["sprite:"+name] = result
	return result

func avatar(figure: String):
	if avatars.has(figure): return avatars[figure]
	if avatars.size() >= 48:
		var first = avatars.keys()[0]
		avatars[first].free(); avatars.erase(first)
	var actor = Avatar.new()
	actor.configure(game.bank,game.metadata)
	actor.set_figure(figure)
	avatars[figure] = actor
	return actor

func head_neck(direction: int) -> Vector2:
	if necks.has(direction): return necks[direction]
	var reference = avatar("hd-180-1")
	var bounds := Rect2()
	var first := true
	for layer in reference.render_layers(direction,false,0):
		if layer.group != "head": continue
		var used: Rect2i = layer.texture.get_image().get_used_rect()
		if not used.has_area(): continue
		var offset: Vector2 = layer.position+Vector2(used.position)
		if layer.flip: offset.x = layer.position.x+layer.texture.get_width()-used.end.x
		var rect := Rect2(offset,used.size)
		bounds = rect if first else bounds.merge(rect); first = false
	necks[direction] = Vector2(bounds.get_center().x,bounds.end.y)
	return necks[direction]

func release() -> void:
	for actor in avatars.values(): actor.free()
	avatars.clear()
	textures.clear();manifest.clear();necks.clear();atlas = null;game = null
