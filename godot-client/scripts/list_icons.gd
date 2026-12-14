extends RefCounted
## A large catalogue must not decode all Nitro atlases inside an RPC callback.
## Keep small independent icons and retire jobs when their list is repopulated.
var pending: Array = []
var textures: Dictionary = {}
var recent: Array[String] = []
var resolve: Callable
func reset():pending.clear();textures.clear();recent.clear()
func begin(items: ItemList):
	items.set_meta("icon_revision",int(items.get_meta("icon_revision",0))+1)
	pending = pending.filter(func(job):return job.target.get_ref() != items)
	items.clear()
func enqueue(items: ItemList,index: int,definition: Dictionary):
	var key := str(definition.get("type",""))+":"+str(int(definition.get("sprite_id",0)))
	if textures.has(key):
		recent.erase(key);recent.append(key);items.set_item_icon(index,textures[key]);return
	pending.append({"target":weakref(items),"index":index,"revision":int(items.get_meta("icon_revision",0)),"key":key,"definition":definition.duplicate(true)})
func process(budget_usec := 2000):
	var deadline := Time.get_ticks_usec()+budget_usec
	while not pending.is_empty() and Time.get_ticks_usec() < deadline:
		var job: Dictionary = pending.pop_front();var items = job.target.get_ref()
		if not is_instance_valid(items) or not preload("res://scripts/ui_lifecycle.gd").current(items) or int(items.get_meta("icon_revision",0)) != int(job.revision) or int(job.index) >= items.item_count:continue
		var texture: Texture2D
		if textures.has(str(job.key)):texture = textures[str(job.key)]
		else:
			texture = resolve.call(job.definition)
			# Retaining an AtlasTexture for a tiny icon pins its full furniture
			# atlas. Preserve its original pixels in an independent small texture.
			if texture is AtlasTexture:
				var pixels := texture.get_image()
				if pixels != null:texture = ImageTexture.create_from_image(pixels)
			textures[str(job.key)] = texture;recent.append(str(job.key))
			while recent.size() > 256:textures.erase(recent.pop_front())
		items.set_item_icon(int(job.index),texture)
