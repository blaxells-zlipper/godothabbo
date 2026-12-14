extends RefCounted
## Original Bank.jar commands. Currency and bank balance commit together;
## an immutable owned receipt resolves a lost acknowledgement after reconnect.
const Mysql = preload("res://mysql.gd")
const Furniture = preload("res://room_furniture.gd")
const Receipts = preload("res://native_receipts.gd")
const KINDS := ["BankDepositCommand","BankWithdrawCommand","BankBalanceCommand"]
var commands;var database;var moderation;var social;var rooms;var receipts
var private_whisper: Callable
var wallet_changed: Callable
var interest
var definitions: Array = JSON.parse_string(FileAccess.get_file_as_string("res://data/bank-commands.json")).commands
func _init(owner):
	commands = owner;database = owner.database;moderation = owner.moderation;social = owner.social;rooms = owner.rooms;receipts = Receipts.new(database)
	interest = preload("res://bank_interest.gd").new(self)
func current(uid: int,peer: int,room: int) -> bool:
	var member: Dictionary = rooms.runtime.membership.get(uid,{})
	return social.peer(uid) == peer and int(member.get("peer",0)) == peer and int(member.get("room",0)) == room
func abort(error := "database_unavailable") -> Dictionary:
	await database.rollback();return {"error":error}
func whisper(uid: int,peer: int,room: int,message: String,bubble := 0):
	if private_whisper.is_valid():private_whisper.call(uid,peer,room,message,bubble)
	else:commands.notice(peer,message)
func text(key: String,fallback: String) -> String:
	var rows: Dictionary = await database.query("SELECT value FROM emulator_texts WHERE `key`=%s" % Mysql.sql_text(key))
	return fallback if rows.has("error") or rows.rows.is_empty() else str(rows.rows[0].value)
func receipt(uid: int,peer: int,params: Dictionary) -> Dictionary:
	if social.peer(uid) != peer:return {"error":"native_bank_session_required"}
	var user: Dictionary = await moderation.account(uid)
	if user.has("error"):return user
	if not Receipts.valid(params.get("request")) or str(params.get("command","")) not in KINDS or not preload("res://room_catalog.gd").integer(params.get("amount")):return {"error":"invalid_bank_receipt_request"}
	var found: Dictionary = await receipts.lookup(uid,str(params.request),"bank.command",{"command":str(params.command),"amount":int(params.amount)})
	if found.has("error"):return found
	return {"backend":"godot","confirmed":found.has("receipt"),"receipt":found.get("receipt",{})}
func execute(uid: int,peer: int,room_id: int,kind: String,args: PackedStringArray,request: String) -> Dictionary:
	var movement := kind != "BankBalanceCommand"
	var amount := 0
	if movement:
		if args.size() != 2 or not Furniture.java_integer(args[1]) or int(args[1]) <= 0:
			whisper(uid,peer,room_id,await text("bank.cmd_bank_deposit.error" if kind == "BankDepositCommand" else "bank.cmd_bank_withdraw.error","Elige una cantidad válida."));return {"success":false,"handled":true}
		amount = int(args[1])
		if not Receipts.valid(request):return {"error":"bank_operation_request_required"}
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var user: Dictionary = await moderation.account(uid,true)
	if user.has("error"):return await abort(str(user.error))
	var identity := {"command":kind,"amount":amount}
	if movement:
		var previous: Dictionary = await receipts.lookup(uid,request,"bank.command",identity)
		if previous.has("error"):return await abort(str(previous.error))
		if previous.has("receipt"):
			await database.rollback()
			if wallet_changed.is_valid():await wallet_changed.call(uid)
			return previous.receipt
	var definition: Dictionary = definitions.filter(func(row):return str(row["class"]) == kind)[0]
	var permission: Dictionary = await commands.permission(uid,room_id,definition)
	if permission.has("error"):return await abort(str(permission.error))
	if not permission.get("allowed",false):return await abort("command_permission_denied")
	var configured: Dictionary = await database.query("SELECT `key`,value FROM emulator_settings WHERE `key` IN ('bank.currency.type','bank.room.ids')")
	if configured.has("error"):return await abort()
	var config := {"bank.currency.type":"5","bank.room.ids":"1;2"}
	for row in configured.rows:config[str(row.key)] = str(row.value)
	if not str(room_id) in str(config["bank.room.ids"]).split(";",true):
		await database.rollback();whisper(uid,peer,room_id,await text("bank.cmds.room.error","No puedes usar el banco en esta sala."));return {"success":false,"handled":true}
	if not Furniture.java_integer(str(config["bank.currency.type"])) or int(config["bank.currency.type"]) < 0:return await abort("invalid_bank_currency_configuration")
	var currency := int(config["bank.currency.type"])
	var balances: Dictionary = await database.query("SELECT id,bank_amount FROM users_settings WHERE user_id=%d ORDER BY id LIMIT 2 FOR UPDATE" % uid)
	if balances.has("error"):return await abort()
	if balances.rows.size() != 1:return await abort("account_settings_unavailable")
	var bank := int(balances.rows[0].bank_amount)
	if bank < 0:return await abort("invalid_bank_balance")
	var wallet: Dictionary = await database.query("SELECT amount FROM users_currency WHERE user_id=%d AND type=%d FOR UPDATE" % [uid,currency])
	if wallet.has("error"):return await abort()
	var available := 0 if wallet.rows.is_empty() else int(wallet.rows[0].amount)
	var prefix := "bank.cmd_bank_balance.success";var fallback := "Tienes %balance% en el banco."
	if movement:
		var delta := amount if kind == "BankDepositCommand" else -amount
		if (delta > 0 and available < amount) or (delta < 0 and bank < amount):
			await database.rollback();whisper(uid,peer,room_id,await text("bank.cmd_bank_deposit.error" if delta > 0 else "bank.cmd_bank_withdraw.funds","Saldo insuficiente."));return {"success":false,"handled":true}
		if bank+delta > 2147483647 or available-delta > 2147483647 or available-delta < 0:return await abort("bank_balance_overflow")
		bank += delta;available -= delta
		var saved: Dictionary = await database.query("UPDATE users_settings SET bank_amount=%d WHERE id=%d AND user_id=%d" % [bank,int(balances.rows[0].id),uid])
		if saved.has("error"):return await abort()
		saved = await database.query("INSERT INTO users_currency(user_id,type,amount) VALUES(%d,%d,%d) ON DUPLICATE KEY UPDATE amount=VALUES(amount)" % [uid,currency,available])
		if saved.has("error"):return await abort()
		prefix = "bank.cmd_bank_deposit.success" if delta > 0 else "bank.cmd_bank_withdraw.success"
		fallback = "Movimiento confirmado: %amount%."
	var message := (await text(prefix,fallback)).replace("%amount%",str(amount)).replace("%balance%",str(bank))
	var result := {"backend":"godot","success":true,"handled":true,"command":kind,"bank":bank,"amount":amount,"currency":currency,"currencyBalance":available,"message":message}
	if movement and (await receipts.save(uid,request,"bank.command",identity,result)).has("error"):return await abort()
	if not current(uid,peer,room_id):return await abort("native_bank_session_required")
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	if current(uid,peer,room_id):whisper(uid,peer,room_id,message)
	if movement and wallet_changed.is_valid():await wallet_changed.call(uid)
	return result
