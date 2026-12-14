extends RefCounted
## Nitro BadgeImageManager/GroupBadgePart: original archive, first-layer
## tint, 39x39 canvas and clamped positions on the original 3x3 grid.
static var cache: Dictionary = {}
static var isometric_cache: Dictionary = {}
static func isometric(texture: Texture2D,width: int,direction: int) -> Texture2D:
	var key := "%d:%d:%d" % [texture.get_instance_id(),width,direction]
	if isometric_cache.has(key):return isometric_cache[key]
	var input := texture.get_image();var difference := float(width)/input.get_width();var tilted := direction in [0,2,4]
	var b := -.5*difference if direction == 2 else .5*difference if tilted else 0.0
	var d := difference*(1.1 if tilted else 1.0);var ty := .5*width if direction == 2 else 0.0
	var height := ceili(width*(1.6 if tilted else 1.0));var output := Image.create(width,height,false,Image.FORMAT_RGBA8)
	for y in range(height):
		for x in range(width):
			var sx := (x+.5)/difference;var sy := (y+.5-b*sx-ty)/d
			if sx >= 0 and sx < input.get_width() and sy >= 0 and sy < input.get_height():output.set_pixel(x,y,input.get_pixel(floori(sx),floori(sy)))
	var result := ImageTexture.create_from_image(output)
	if isometric_cache.size() >= 128:isometric_cache.erase(isometric_cache.keys()[0])
	isometric_cache[key] = result;return result
static func texture(bank,code: String) -> Texture2D:
	if cache.has(code):return cache[code]
	var definitions: Variant = preload("res://scripts/nitro_assets.gd").json_file("res://data/guild-parts.json")
	if not definitions is Array:return null
	var known := {};var colors := {}
	for entry in definitions:
		var type := str(entry.type).to_lower()
		if type in ["base","symbol"]:known[type+":"+str(int(entry.id))] = [str(entry.firstvalue),str(entry.secondvalue)]
		elif type == "base_color":colors[int(entry.id)] = str(entry.firstvalue)
	var output := Image.create(39,39,false,Image.FORMAT_RGBA8);var expression := RegEx.new();expression.compile("[bs][0-9]{4,6}")
	var count := 0
	for match in expression.search_all(code):
		var part: String = match.get_string();var short := part.length() == 6;var id := int(part.substr(1,2 if short else 3));var color := int(part.substr(3 if short else 4,2));var position := 0 if part.length() < 6 else int(part.substr(5 if short else 6,1));var first := true
		for name in known.get(("base" if part.begins_with("b") else "symbol")+":"+str(id),[]):
			if str(name).is_empty():continue
			var asset: Dictionary = bank.sprite("bundled/generic","group_badge","badgepart_"+str(name).trim_suffix(".png").trim_suffix(".gif"))
			if asset.is_empty():continue
			var image: Image = asset.texture.get_image();image.convert(Image.FORMAT_RGBA8)
			if first:
				var tint := Color("#"+str(colors.get(color,"ffffff")))
				for y in range(image.get_height()):
					for x in range(image.get_width()):image.set_pixel(x,y,image.get_pixel(x,y)*tint)
			first = false
			var at := Vector2i(floori(clampf((position%3)*13+6.5-image.get_width()/2.0,0,39-image.get_width())),floori(clampf((position/3)*13+6.5-image.get_height()/2.0,0,39-image.get_height())))
			output.blend_rect(image,Rect2i(Vector2i.ZERO,image.get_size()),at);count += 1
	if count == 0:return null
	var result := ImageTexture.create_from_image(output)
	if cache.size() >= 128:cache.erase(cache.keys()[0])
	cache[code] = result;return result
