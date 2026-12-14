extends Node
## Native credential admission for the classic hotel.
signal state_changed(message: String)
signal session_ready(ticket: String, room_id: int)
signal native_session_ready(identity: Dictionary)
signal native_authenticated(identity: Dictionary)
signal two_factor_required
signal session_reset
var session_active := false
var http_requests_started := 0
var generation := 0
var native_login_url: String = str(ProjectSettings.get_setting("hitty/native_login_url"))
var native = preload("res://scripts/native_backend.gd").new()

func _ready() -> void:
	add_child(native)
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("--native-login-url="):
			var candidate := argument.trim_prefix("--native-login-url=")
			if candidate.begins_with("ws://") or candidate.begins_with("wss://"):native_login_url = candidate

func invalidate() -> void:
	native.reset()
	generation += 1
	session_active = false
	session_reset.emit()

func login(username: String, password: String) -> void:
	invalidate()
	var token := generation
	state_changed.emit("Iniciando sesión…")
	native.connect_authentication(native_login_url)
	var result: Dictionary = await native.authentication_request("auth.login",{"username":username,"password":password.left(72)})
	if token == generation:native_admission(result)

func verify_two_factor(code: String) -> void:
	var token := generation
	var admission: Dictionary = await native.authentication_request("auth.two-factor",{"code":code})
	if token != generation:return
	if admission.get("error") == "invalid_two_factor_code":two_factor_required.emit()
	native_admission(admission)

func refresh_session() -> void:
	var token := generation
	var admission: Dictionary = await native.request("auth.status")
	if token == generation:native_admission(admission)

static func native_auth_message(error: String) -> String:
	return {"account_not_found":"No se encontró ninguna cuenta con ese usuario.","invalid_password":"La contraseña ingresada es incorrecta.","invalid_login":"Escribe tu usuario y contraseña.","account_banned":"Tu cuenta se encuentra suspendida o baneada.","invalid_two_factor_code":"El código de seis dígitos es incorrecto.","two_factor_challenge_expired":"La verificación caducó. Inicia sesión de nuevo.","two_factor_attempts_exceeded":"Se agotaron los intentos. Inicia sesión de nuevo.","two_factor_challenge_changed":"La sesión cambió. Inicia sesión de nuevo.","two_factor_configuration_invalid":"No se pudo comprobar la configuración de verificación de tu cuenta.","login_rate_limited":"Espera un momento antes de volver a intentarlo.","account_owned_by_legacy_service":"Cierra la otra sesión del juego antes de entrar.","native_authentication_not_enabled":"El acceso de este servidor todavía no está habilitado.","database_commit_uncertain":"No se confirmó el acceso. Vuelve a iniciar sesión.","password_format_unsupported":"No se pudo verificar el formato de contraseña de esta cuenta."}.get(error,"No se pudo iniciar sesión. Inténtalo nuevamente.")

func native_admission(data: Dictionary) -> void:
	if data.has("error"):
		state_changed.emit(native_auth_message(str(data.error)))
		return
	if data.get("requires2fa",false):
		two_factor_required.emit()
		return
	if not data.get("authenticated",false):
		state_changed.emit("No se pudo iniciar sesión.")
		return
	session_active = true
	native_authenticated.emit({"userId":int(data.userId),"username":str(data.username)})
	native_session_ready.emit(data)

func api(_path: String, _fields: Dictionary = {}) -> Dictionary:
	return {"error":"native_session_required"}
