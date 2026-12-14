extends Control
## Original active Nitro border-image, pointer, animated artwork and CSS metrics.
## Texture data is supplied locally, including original GIF frame durations.
static var metadata: Dictionary = {}
static var textures := {}
static var animations := {}
const LevelName = preload("res://scripts/level_name_style.gd")
var actor
var key := ""
var paragraph := TextParagraph.new()
var box := Vector2.ZERO
var skin := {}
var text_color := Color.BLACK
var portrait
var frame_key := ""
var styled_label: RichTextLabel
var name_runs: Array = []
var message: Dictionary = {}
class Portrait extends Control:
	var actor
	var portrait_offset := Vector2.ZERO
	func _draw():
		if not is_instance_valid(actor) or actor.unit_type == 2:return
		draw_set_transform(Vector2(15,44)+portrait_offset,0,Vector2(.5,.5))
		for layer in actor.render_layers(2,false,0):
			if str(layer.get("part","")) not in ["hd","hr","ha","he","ea","fa"]:continue
			var texture: Texture2D = layer.texture
			var rect := Rect2(layer.position,texture.get_size())
			if layer.flip:rect.size.x = -rect.size.x
			draw_texture_rect(texture,rect,false,layer.color)
		draw_set_transform(Vector2.ZERO)
static func prepare():
	if metadata.is_empty():metadata = JSON.parse_string(FileAccess.get_file_as_string("res://data/chat-bubble-styles.json"))
static func style(id: int) -> Dictionary:
	prepare();return metadata.styles.get(str(id),metadata.styles["0"])
static func texture(path: String,clock: float) -> Texture2D:
	if path.is_empty():return null
	if path.ends_with(".json"):
		if not animations.has(path):animations[path] = JSON.parse_string(FileAccess.get_file_as_string(path))
		var frames: Array = animations[path].frames;var length := 0
		for frame in frames:length += maxi(10,int(frame.milliseconds))
		var time := int(clock*1000)%maxi(1,length)
		for frame in frames:
			time -= maxi(10,int(frame.milliseconds))
			if time<0:return texture(str(frame.texture),clock)
		return null
	if not textures.has(path):textures[path] = load(path)
	return textures[path]
func _ready():
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	portrait = Portrait.new();portrait.actor = actor;portrait.clip_contents = true;portrait.mouse_filter = Control.MOUSE_FILTER_IGNORE;add_child(portrait)
	styled_label = RichTextLabel.new();styled_label.mouse_filter = Control.MOUSE_FILTER_IGNORE;styled_label.scroll_active = false;styled_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART;styled_label.hide();add_child(styled_label)
func sync():
	if not is_instance_valid(actor):return
	var text := str(message.get("text",actor.speech))
	var kind := str(message.get("kind",actor.speech_kind))
	var style_id := int(message.get("style",actor.speech_style))
	visible = not text.is_empty() and (not message.is_empty() or (actor.speech_time>0 and not actor.get_meta("chat_overlay",false)))
	if not visible:return
	var name_style: Dictionary = message.get("nameStyle",actor.get_meta("level_chat_style",{}))
	var current := text+"|"+kind+"|"+str(style_id)+"|"+str(actor.actor_name)+"|"+str(actor.figure)+"|"+str(name_style)
	if current != key:
		key = current;skin = style(style_id);text_color = Color(str(skin.text_color))
		if kind == "whisper" and not skin.whisper_inherit:text_color = Color("595959")
		var font: Font = preload("res://assets/Ubuntu-b.ttf") if kind == "shout" else preload("res://assets/Ubuntu-R.ttf")
		if kind == "whisper" and not skin.whisper_inherit:
			var italic := FontVariation.new();italic.base_font = font;italic.variation_transform = Transform2D(Vector2(1,0),Vector2(-.16,1),Vector2.ZERO);font = italic
		var bold: Font = preload("res://assets/Ubuntu-b.ttf")
		var font_size := 15 if kind == "talk" else 13
		var display_name := LevelName.plain(str(actor.actor_name),name_style)
		var name_text := "" if skin.hide_username else display_name+": "
		var margin := float(skin.margin_left)
		var width := minf(350-margin-10,bold.get_string_size(name_text,HORIZONTAL_ALIGNMENT_LEFT,-1,13).x+font.get_string_size(text,HORIZONTAL_ALIGNMENT_LEFT,-1,font_size).x)
		paragraph.clear();paragraph.width = maxf(1,width);paragraph.break_flags = TextServer.BREAK_MANDATORY|TextServer.BREAK_WORD_BOUND|TextServer.BREAK_ADAPTIVE
		if not name_text.is_empty():paragraph.add_string(name_text,bold,13)
		paragraph.add_string(text,font,font_size)
		box = Vector2(maxf(51,paragraph.get_size().x+margin+10),maxf(25,paragraph.get_size().y+10))
		name_runs.clear()
		styled_label.visible = not name_text.is_empty() and not name_style.is_empty()
		if styled_label.visible:
			name_runs = LevelName.runs(str(actor.actor_name),name_style,text_color)
			styled_label.clear();styled_label.position = Vector2(margin+4,5)
			styled_label.add_theme_constant_override("line_separation",0)
			styled_label.add_theme_color_override("default_color",text_color)
			styled_label.add_theme_font_override("normal_font",font);styled_label.add_theme_font_size_override("normal_font_size",font_size)
			styled_label.push_font(bold);styled_label.push_font_size(13)
			for segment in name_runs:
				styled_label.push_color(segment.color);styled_label.add_text(str(segment.text));styled_label.pop()
			styled_label.add_text(": ");styled_label.pop();styled_label.pop();styled_label.add_text(text)
			styled_label.size = Vector2(paragraph.width,paragraph.get_size().y+2)
			styled_label.size.y = maxf(styled_label.size.y,styled_label.get_content_height())
			box.y = maxf(box.y,styled_label.size.y+10)
		size = box;position = Vector2(-box.x/2,-87-box.y)
		portrait.position = Vector2(1,-1);portrait.size = Vector2(30,maxf(1,box.y-.5));portrait.visible = not skin.hide_portrait
		portrait.actor = actor;portrait.portrait_offset = Vector2(float(skin.portrait_left)+9.25,float(skin.portrait_top)+15);portrait.queue_redraw()
		if message.is_empty():
			actor.speech_layout = paragraph;actor.speech_box = box;actor.speech_layout_key = current
		queue_redraw()
	var animated := str(skin.get("body","")).ends_with(".json") or str(skin.get("icon","")).ends_with(".json") or str(skin.get("pointer","")).ends_with(".json")
	if animated:
		var next := str(int(actor.clock*100))
		if frame_key != next:frame_key = next;queue_redraw()
func _draw():
	if skin.is_empty() or not is_instance_valid(actor):return
	var body := texture(str(skin.body),actor.clock)
	if body == null:return
	var border := StyleBoxTexture.new();border.texture = body;var sides := [SIDE_TOP,SIDE_RIGHT,SIDE_BOTTOM,SIDE_LEFT]
	for index in range(4):
		border.set_texture_margin(sides[index],float(skin.slice[index]));border.set_expand_margin(sides[index],float(skin.outset[index]))
	border.axis_stretch_horizontal = StyleBoxTexture.AXIS_STRETCH_MODE_TILE;border.axis_stretch_vertical = StyleBoxTexture.AXIS_STRETCH_MODE_TILE
	draw_style_box(border,Rect2(Vector2.ZERO,box))
	var pointer := texture(str(skin.get("pointer","")),actor.clock)
	var pointer_size := Vector2(float(skin.get("pointer_width",9)),float(skin.get("pointer_height",6)))
	if pointer != null and pointer_size.x>0 and pointer_size.y>0:draw_texture_rect(pointer,Rect2(Vector2(floorf((box.x-pointer_size.x)/2),box.y-float(skin.pointer_bottom)-pointer_size.y),pointer_size),false)
	var icon := texture(str(skin.get("icon","")),actor.clock)
	if icon != null:draw_texture_rect(icon,Rect2(float(skin.get("icon_left",3)),float(skin.get("icon_top",2)),float(skin.get("icon_width",icon.get_width())),float(skin.get("icon_height",icon.get_height()))),false)
	if not styled_label.visible:paragraph.draw(get_canvas_item(),Vector2(float(skin.margin_left)+4,5),text_color)
