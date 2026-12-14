extends RefCounted
## Native counterpart of the active hitty.fun .hitty-rpg window overrides.
## Source: assets/css/world-hud-reference.css, confirmed on the live site.
const FOREGROUND := Color("192c38")
const CONTENT := Color("e7eff1")
const HEADER := Color("263948")
const HIGHLIGHT := Color("080e14")

static func box(background: Color,border: Color,width := 1,radius := 3,margin := 5) -> StyleBoxFlat:
	var result := StyleBoxFlat.new();result.bg_color = background;result.border_color = border
	result.set_border_width_all(width);result.set_corner_radius_all(radius);result.set_content_margin_all(margin)
	return result

static func create_theme() -> Theme:
	var theme := Theme.new();theme.default_font = preload("res://assets/Ubuntu-R.ttf");theme.default_font_size = 13
	for type in ["Label","Button","OptionButton","LineEdit","TextEdit","ItemList","CheckBox","CheckButton","SpinBox"]:
		theme.set_color("font_color",type,FOREGROUND);theme.set_color("font_focus_color",type,FOREGROUND)
		theme.set_color("font_hover_color",type,FOREGROUND);theme.set_color("font_pressed_color",type,FOREGROUND)
		theme.set_color("font_disabled_color",type,Color("777777"))
	var panel := box(CONTENT,Color.WHITE);theme.set_stylebox("panel","PanelContainer",panel)
	for type in ["Button","OptionButton"]:
		theme.set_font("font",type,preload("res://assets/Ubuntu-b.ttf"))
		for state in ["normal","hover","pressed","disabled"]:
			var color: Color = {"normal":Color("c8d5dc"),"hover":Color("deebf2"),"pressed":Color("ffd638"),"disabled":Color("bdbbb8")}[state]
			var style := box(color,HIGHLIGHT if state != "disabled" else Color("999999"),2,3,6)
			style.content_margin_top = 3;style.content_margin_bottom = 4;style.border_width_bottom = 2
			theme.set_stylebox(state,type,style)
		for state in ["normal","hover","pressed"]:theme.set_color("font_"+state+"_color" if state != "normal" else "font_color",type,Color("243745"))
		theme.set_stylebox("focus",type,box(Color(0,0,0,0),Color("299ccc"),2,3,0))
	for type in ["LineEdit","TextEdit","ItemList"]:
		var field := box(Color("f8faf6"),Color("78909b"),1,2,5);field.border_width_bottom = 2
		theme.set_stylebox("panel" if type == "ItemList" else "normal",type,field)
		theme.set_stylebox("read_only",type,field);theme.set_stylebox("focus",type,box(Color(0,0,0,0),Color("299ccc"),1,2,0))
		theme.set_color("font_placeholder_color",type,Color("626c78"));theme.set_color("font_readonly_color",type,FOREGROUND)
		theme.set_color("font_selected_color",type,FOREGROUND)
		theme.set_stylebox("selected",type,box(Color("fff0a8"),Color("b88400"),2,1,3))
		theme.set_stylebox("selected_focus",type,box(Color("fff0a8"),Color("b88400"),2,1,3))
	theme.set_color("font_color","PopupMenu",FOREGROUND);theme.set_stylebox("panel","PopupMenu",box(CONTENT,Color.BLACK))
	theme.set_stylebox("hover","PopupMenu",box(HEADER,HIGHLIGHT));theme.set_constant("v_separation","PopupMenu",5)
	for type in ["TabBar","TabContainer"]:
		theme.set_stylebox("tab_selected",type,box(Color("ffd638"),HIGHLIGHT,1,3,5))
		theme.set_stylebox("tab_unselected",type,box(Color("c8d5dc"),Color("78909b"),1,3,5))
		theme.set_stylebox("tab_hovered",type,box(Color("deebf2"),Color("78909b"),1,3,5))
		theme.set_color("font_selected_color",type,FOREGROUND)
		theme.set_color("font_unselected_color",type,FOREGROUND)
		theme.set_color("font_hovered_color",type,FOREGROUND)
	theme.set_stylebox("panel","TabContainer",box(CONTENT,Color("78909b")))
	return theme

static func style_tab(button: Button,selected: bool) -> void:
	button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	button.disabled = selected
	if not selected:return
	button.add_theme_stylebox_override("disabled",box(Color("ffd638"),HIGHLIGHT,1,3,5))
	button.add_theme_color_override("font_disabled_color",FOREGROUND)

static func style_action(button: Button,label: String):
	if label not in ["Crear","Crear sala","Guardar","Comprar","Comprar selección","Iniciar sesión","Verificar"]:return
	var color := Color("59a535") if label in ["Crear","Crear sala","Guardar"] else Color("287fa9")
	for state in ["normal","hover","pressed"]:
		var skin := box(color if state == "normal" else color.lightened(.12) if state == "hover" else color.darkened(.12),HIGHLIGHT,2,3,6)
		skin.content_margin_top = 4;skin.content_margin_bottom = 5
		button.add_theme_stylebox_override(state,skin)
		button.add_theme_color_override("font_"+state+"_color" if state != "normal" else "font_color",Color.WHITE)

static var pixel_theme: Theme
const PIXEL_FONT = preload("res://assets/volter.ttf")

static func pixel_box(asset: String,margin := 6) -> StyleBoxTexture:
	var frame := StyleBoxTexture.new()
	frame.texture = load("res://assets/hud/pixel/"+asset+".png")
	frame.axis_stretch_horizontal = StyleBoxTexture.AXIS_STRETCH_MODE_TILE
	frame.axis_stretch_vertical = StyleBoxTexture.AXIS_STRETCH_MODE_TILE
	for side in [SIDE_LEFT,SIDE_TOP,SIDE_RIGHT,SIDE_BOTTOM]:
		frame.set_texture_margin(side,7);frame.set_content_margin(side,margin)
	return frame

static func classic_pixel_theme() -> Theme:
	if pixel_theme != null:return pixel_theme
	pixel_theme = create_theme()
	pixel_theme.default_font = PIXEL_FONT
	pixel_theme.default_font_size = 12
	for type in ["Label","Button","OptionButton","LineEdit","TextEdit","ItemList","CheckBox","CheckButton","SpinBox","PopupMenu"]:
		pixel_theme.set_font("font",type,PIXEL_FONT)
		for color in ["font_color","font_hover_color","font_pressed_color","font_focus_color"]:
			pixel_theme.set_color(color,type,Color("fff0c8"))
		pixel_theme.set_color("font_placeholder_color",type,Color("b6b096"))
	for type in ["Button","OptionButton"]:
		pixel_theme.set_stylebox("normal",type,pixel_box("buttons/empty-slot",8))
		pixel_theme.set_stylebox("hover",type,pixel_box("buttons/button-well",8))
		pixel_theme.set_stylebox("pressed",type,box(Color("655632"),Color("d9ba70"),2,0,8))
		pixel_theme.set_stylebox("disabled",type,box(Color("353a30"),Color("555b46"),1,0,8))
	for type in ["LineEdit","TextEdit","ItemList"]:
		pixel_theme.set_stylebox("panel" if type == "ItemList" else "normal",type,box(Color("222a24"),Color("7b7854"),1,0,6))
		pixel_theme.set_color("font_readonly_color",type,Color("fff0c8"))
		pixel_theme.set_color("font_selected_color",type,Color("fff0c8"))
		pixel_theme.set_stylebox("selected",type,box(Color("5f5234"),Color("b28b4d"),1,0,4))
	pixel_theme.set_stylebox("panel","PopupMenu",pixel_box("panels/dock-panel",6))
	pixel_theme.set_stylebox("hover","PopupMenu",box(Color("534a30"),Color("9b8050"),1,0,5))
	pixel_theme.set_stylebox("panel","PanelContainer",box(Color("343b2f"),Color("827652"),1,0,6))
	pixel_theme.set_stylebox("panel","TabContainer",box(Color("30372e"),Color("827652"),1,0,6))
	return pixel_theme

static func install(win: Window,theme: Theme,pixel := false) -> VBoxContainer:
	win.borderless = true;win.theme = theme
	win.set_meta("original_client_skin",true)
	var frame := PanelContainer.new();frame.name = "NitroCard"
	frame.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var border := pixel_box("panels/dock-panel",8) if pixel else StyleBoxTexture.new()
	if not pixel:
		border.texture = load("res://assets/ui/window/panel-steel.svg")
		for side in [SIDE_LEFT,SIDE_TOP,SIDE_RIGHT,SIDE_BOTTOM]:border.set_texture_margin(side,12);border.set_content_margin(side,10)
	frame.add_theme_stylebox_override("panel",border);win.add_child(frame)
	var column := VBoxContainer.new();column.add_theme_constant_override("separation",0);frame.add_child(column)
	var header := PanelContainer.new();header.name = "NitroHeader";header.custom_minimum_size.y = 34
	var header_style := box(Color(0,0,0,0),HIGHLIGHT,0,0,5);header_style.border_width_bottom = 3
	header.add_theme_stylebox_override("panel",header_style);column.add_child(header)
	var gradient := GradientTexture2D.new();gradient.width = 2;gradient.height = 34;gradient.fill_from = Vector2.ZERO;gradient.fill_to = Vector2(0,1)
	gradient.gradient = Gradient.new();gradient.gradient.colors = PackedColorArray([Color("595b41"),Color("30372d")] if pixel else [Color("334d60"),Color("172532")])
	var fill := TextureRect.new();fill.texture = gradient;fill.expand_mode = TextureRect.EXPAND_IGNORE_SIZE;fill.mouse_filter = Control.MOUSE_FILTER_IGNORE;header.add_child(fill)
	var row := HBoxContainer.new();row.mouse_filter = Control.MOUSE_FILTER_PASS;header.add_child(row)
	var caption := Label.new();caption.text = win.title;caption.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	caption.size_flags_horizontal = Control.SIZE_EXPAND_FILL;caption.mouse_filter = Control.MOUSE_FILTER_IGNORE
	caption.add_theme_font_override("font",PIXEL_FONT if pixel else preload("res://assets/Ubuntu-b.ttf"));caption.add_theme_color_override("font_color",Color("fff0c8") if pixel else Color.WHITE)
	caption.add_theme_font_size_override("font_size",16)
	caption.add_theme_color_override("font_shadow_color",Color(0,0,0,.25));caption.add_theme_constant_override("shadow_offset_y",2);row.add_child(caption)
	var close := Button.new();close.name = "CloseWindow";close.text = "×";close.tooltip_text = "Cerrar"
	close.custom_minimum_size = Vector2(18,18);close.focus_mode = Control.FOCUS_NONE
	for state in ["normal","hover","pressed"]:close.add_theme_stylebox_override(state,box(Color("b82d1d") if state == "normal" else Color("d4402b") if state == "hover" else Color("a22819"),Color("7c130d"),1,2,0))
	close.pressed.connect(func():win.close_requested.emit());row.add_child(close)
	if pixel:
		for state in ["normal","hover","pressed"]:close.add_theme_stylebox_override(state,pixel_box("buttons/button-well",0))
	var dragging := [false]
	header.gui_input.connect(func(event):
		if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:dragging[0] = event.pressed
		elif event is InputEventMouseMotion and dragging[0] and event.button_mask & MOUSE_BUTTON_MASK_LEFT:
			var screen := Vector2i(win.get_parent().get_viewport().get_visible_rect().size)
			var bounds := (screen-win.size).max(Vector2i.ZERO)
			win.position = (win.position+Vector2i(event.relative)).clamp(Vector2i.ZERO,bounds))
	var body := PanelContainer.new();body.name = "NitroBody";body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body.add_theme_stylebox_override("panel",box(Color("30372e"),Color("726849"),1,0,0) if pixel else box(CONTENT,Color.WHITE,1,0,0));column.add_child(body)
	var margin := MarginContainer.new();margin.size_flags_vertical = Control.SIZE_EXPAND_FILL;body.add_child(margin)
	for side in ["left","right","top","bottom"]:margin.add_theme_constant_override("margin_"+side,7)
	var content := VBoxContainer.new();content.name = "NitroContent";content.add_theme_constant_override("separation",5);margin.add_child(content)
	return content
