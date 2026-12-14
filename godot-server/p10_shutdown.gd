extends RefCounted
## Graceful native shutdown scheduler. No OS process commands, timers or public
## stop are performed here: root owns checkpoint+finish and its serialized tick.
const Numeric=preload("res://clothing_validation.gd")
var owner_ref: WeakRef
var owner:
	get:return owner_ref.get_ref()
var pending: Dictionary={}
var finished:=false
var busy:=false
var clock: Callable=func():return int(Time.get_unix_time_from_system())
var trading_guard: Callable
var checkpoint: Callable
var finish: Callable
func _init(parent):owner_ref=weakref(parent)
static func plan(args: PackedStringArray) -> Dictionary:
	var minutes:=0;var reason: String="-"
	if args.size()>2:reason=" ".join(args.slice(1))+" "
	elif args.size()==2:
		var parsed: Variant=Numeric.integer(args[1])
		if parsed==null:reason=args[1]
		else:minutes=int(parsed)
	return {"minutes":minutes,"reason":reason}
func active() -> bool:return not pending.is_empty()
func due() -> bool:return active() and not finished and not busy and int(clock.call())>=int(pending.deadline)
func schedule(f: Dictionary,args: PackedStringArray,key: String) -> Dictionary:
	if not trading_guard.is_valid() or not checkpoint.is_valid() or not finish.is_valid():return {"error":"native_shutdown_callbacks_required"}
	if not owner.current(f):return {"error":"room_session_required"}
	var desired:=plan(args)
	if active():
		if int(pending.uid)==int(f.uid) and str(pending.request)==key and int(pending.minutes)==int(desired.minutes) and str(pending.reason)==str(desired.reason):return {"scheduled":true,"replayed":true,"deadline":int(pending.deadline),"minutes":int(pending.minutes)}
		return {"error":"native_shutdown_already_scheduled"}
	var guarded: Variant=await trading_guard.call(true)
	if not guarded is Dictionary or guarded.has("error"):return guarded if guarded is Dictionary else {"error":"native_shutdown_trade_gate_failed"}
	if not owner.current(f):
		await trading_guard.call(false)
		return {"error":"room_session_required"}
	pending={"uid":int(f.uid),"request":key,"minutes":int(desired.minutes),"reason":str(desired.reason),"deadline":int(clock.call())+maxi(0,int(desired.minutes))*60}
	var message: String=await owner.text("generic.shutdown","El hotel se cerrará en %minutes% minutos.",{"minutes":int(desired.minutes)})
	message=message.replace("%minutes%",str(desired.minutes))
	if str(desired.reason)!="-":
		message=await owner.text("generic.warning","Aviso")+"\n"+message+"\n"+await owner.text("generic.reason.specified","Motivo")+": "+str(desired.reason)+"\n- "+str(f.actor.name)
	for uid in owner.social.sessions.keys():
		var peer: int=owner.social.peer(int(uid))
		if peer>0:
			owner.commands.event.emit([peer],"commands.shutdown",{"minutes":int(desired.minutes),"deadline":int(pending.deadline),"reason":str(desired.reason),"message":message})
	return {"scheduled":true,"deadline":int(pending.deadline),"minutes":int(desired.minutes)}
func step() -> Dictionary:
	if not due():return {"due":false,"finished":finished}
	busy=true
	var saved: Variant=await checkpoint.call()
	if not saved is Dictionary or saved.has("error"):
		busy=false;return saved if saved is Dictionary else {"error":"native_shutdown_checkpoint_failed"}
	var stopped: Variant=await finish.call()
	busy=false
	if not stopped is Dictionary or stopped.has("error"):return stopped if stopped is Dictionary else {"error":"native_shutdown_finish_failed"}
	finished=true
	return {"finished":true,"checkpoint":saved,"stop":stopped}
