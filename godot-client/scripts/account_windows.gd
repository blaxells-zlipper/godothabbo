extends Node
const Ui = preload("res://scripts/ui_lifecycle.gd")
## The same native account forms are available before and after admission.
var game
var busy := false
var last_result: Dictionary = {}
var last_method := ""
var operation := 0
func _ready():
	game.cms.session_reset.connect(func():operation += 1;busy = false;last_result.clear();last_method = "")
func dialog(caption: String,size: Vector2i) -> VBoxContainer:
	var outer: VBoxContainer = game.make_dialog(caption,size);var scroll := ScrollContainer.new();scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL;scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED;outer.add_child(scroll)
	var content := VBoxContainer.new();content.size_flags_horizontal = Control.SIZE_EXPAND_FILL;content.add_theme_constant_override("separation",8);scroll.add_child(content);return content
func field(parent: Node, caption: String, secret := false) -> LineEdit:
	var control := LineEdit.new();control.placeholder_text = caption;control.secret = secret;parent.add_child(control);return control
func note(parent: Node) -> Label:
	var control := Label.new();control.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART;parent.add_child(control);return control
static func message(error: String) -> String:
	return {"invalid_username":"Usa entre 3 y 15 letras, números, puntos, guiones o guiones bajos.","username_exists":"Ese usuario ya está registrado.","registration_conflict":"Ese usuario acaba de registrarse. Elige otro nombre.","invalid_registration_password":"Usa al menos cinco letras minúsculas y hasta 72 bytes.","invalid_new_password":"La contraseña debe tener al menos 6 caracteres.","invalid_recovery_password":"Usa al menos 8 caracteres, con mayúsculas y minúsculas.","password_confirmation_mismatch":"Las contraseñas no coinciden.","invalid_gender":"Selecciona un género.","invalid_password":"La contraseña actual es incorrecta.","invalid_email":"Escribe un correo válido.","email_exists":"Ese correo ya está en uso.","invalid_recovery_code":"El código es incorrecto o ha caducado.","recovery_account_unavailable":"No hay una cuenta verificada disponible con ese correo.","recovery_delivery_unavailable":"La recuperación por correo todavía no está disponible.","recovery_delivery_failed":"No se pudo enviar el correo. Inténtalo más tarde.","invalid_two_factor_code":"El código de verificación es incorrecto.","two_factor_setup_expired":"La configuración caducó. Genera una clave nueva.","two_factor_already_enabled":"La verificación ya está activada.","account_rate_limited":"Espera un minuto antes de volver a intentarlo.","native_account_management_not_enabled":"La gestión de cuentas todavía no está disponible.","database_commit_uncertain":"No se confirmó el cambio. Consulta el estado antes de repetirlo.","session_replaced":"La sesión cambió. Inicia sesión de nuevo.","credentials_changed":"Las credenciales cambiaron. Inicia sesión de nuevo."}.get(error,"No se pudo completar el cambio. Inténtalo de nuevo.")
func send(method: String, values: Dictionary, feedback: Label, before := false) -> Dictionary:
	if busy:return {"error":"request_in_progress"}
	busy = true;operation += 1;var token := operation;var generation: int = game.cms.generation
	if is_instance_valid(feedback):feedback.text = "Procesando…"
	var result: Dictionary = await game.cms.native.authentication_request(method,values) if before else await game.cms.native.request(method,values)
	if token != operation or generation != game.cms.generation:return {"cancelled":true}
	busy = false;last_result = result;last_method = method
	if Ui.current(feedback):feedback.text = message(str(result.error)) if result.has("error") else "Cambio completado."
	return result
func before_connection() -> void:
	game.cms.invalidate();game.cms.native.connect_authentication(game.cms.native_login_url)
func return_to_access() -> void:
	game.disconnect_to_reference()
	if not game.use_access_home():game.show_connect()
func show_register() -> void:
	var content: VBoxContainer = game.entry_content("Crear cuenta",Vector2i(460,390))
	var username := field(content,"Nuevo usuario");var password := field(content,"Nueva contraseña",true);var confirmation := field(content,"Repetir contraseña",true)
	var gender := OptionButton.new();gender.add_item("Masculino",0);gender.add_item("Femenino",1);content.add_child(gender)
	game.services.note(content,"Usa al menos cinco letras minúsculas y hasta 72 bytes.")
	var feedback := note(content)
	var submit: Button = game.add_button(content,"Crear cuenta",func():
		if busy or not Ui.current(content):return
		var values := {"username":username.text,"password":password.text,"confirmation":confirmation.text,"gender":"M" if gender.selected == 0 else "F"}
		password.clear();confirmation.clear();before_connection()
		var result := await send("auth.register",values,feedback,true)
		if Ui.current(content) and result.get("authenticated",false):await game.cms.native_admission(result))
	if game.access_home_visible():preload("res://scripts/access_home.gd").primary(submit)
	game.add_button(content,"Volver al acceso",func():
		if not busy:game.show_connect())
	username.grab_focus()
func show_recovery() -> void:
	var content: VBoxContainer = game.entry_content("Recuperar cuenta",Vector2i(460,450))
	if game.access_home_visible():game.services.note(content,"Usa el correo verificado de tu cuenta.")
	var email := field(content,"Correo de la cuenta");var feedback := note(content)
	game.add_button(content,"Enviar código",func():
		if busy:return
		before_connection();var result := await send("auth.recover.request",{"email":email.text},feedback,true)
		if result.get("success",false) and Ui.current(feedback):feedback.text = "Revisa tu correo. El código caduca en 12 horas.")
	var code := field(content,"Código de recuperación");var password := field(content,"Nueva contraseña",true);var confirmation := field(content,"Repetir contraseña",true)
	game.add_button(content,"Restablecer contraseña",func():
		if busy:return
		var values := {"email":email.text,"code":code.text,"newPassword":password.text,"confirmation":confirmation.text};code.clear();password.clear();confirmation.clear()
		before_connection();var result := await send("auth.recover.complete",values,feedback,true)
		if result.get("success",false) and Ui.current(feedback):feedback.text = "Contraseña restablecida. Ya puedes iniciar sesión.")
	game.add_button(content,"Volver al acceso",func():
		if not busy:game.show_connect())
	email.grab_focus()
func show_account() -> void:
	var content = dialog("Mi cuenta",Vector2i(500,640));var feedback := note(content)
	var current := field(content,"Contraseña actual",true)
	var email := field(content,"Nuevo correo")
	game.add_button(content,"Cambiar correo",func():
		var password := current.text;current.clear();await send("account.email",{"password":password,"email":email.text},feedback))
	var password := field(content,"Nueva contraseña",true);var confirmation := field(content,"Repetir contraseña",true)
	game.add_button(content,"Cambiar contraseña",func():
		var values := {"password":current.text,"newPassword":password.text,"confirmation":confirmation.text};current.clear();password.clear();confirmation.clear();await send("account.password",values,feedback))
	var secret := LineEdit.new();secret.editable = false;secret.placeholder_text = "Clave del autenticador";content.add_child(secret)
	game.add_button(content,"Configurar verificación",func():
		var result := await send("account.two-factor.begin",{},feedback)
		if result.has("secret") and Ui.current(secret):secret.text = str(result.secret);feedback.text = "Añade esta clave a tu autenticador y verifica su código.")
	var code := field(content,"Código de verificación")
	game.add_button(content,"Activar verificación",func():
		var values := {"password":current.text,"code":code.text};current.clear();code.clear();var result := await send("account.two-factor.enable",values,feedback)
		if result.get("success",false) and Ui.current(secret):secret.clear())
	game.add_button(content,"Desactivar verificación",func():
		var values := {"password":current.text,"code":code.text};current.clear();code.clear();await send("account.two-factor.disable",values,feedback))
	game.add_button(content,"Desactivar mi cuenta",func():
		var values := {"password":current.text,"code":code.text};current.clear();code.clear();var result := await send("account.deactivate",values,feedback)
		if result.get("success",false):return_to_access())
	game.add_button(content,"Cerrar sesión",func():
		var result := await send("account.logout",{},feedback)
		if result.get("success",false):return_to_access())
	var result := await send("account.status",{},feedback)
	if Ui.current(feedback) and result.has("account"):feedback.text = "Usuario: %s\nCorreo: %s\nVerificación: %s" % [result.account.username,str(result.account.get("mail","")),"activa" if int(result.account.twoFactor) == 1 else "inactiva"]
