extends RefCounted
## Nitro particle integration: 0.1 time step, Verlet, fuse, burst and fade.
var definition: Dictionary = {}
var live: Array = []
var position := Vector3.ZERO
var previous := Vector3.ZERO
var age := 0
var emitted := 0
var ignited := false
var visible_burst := false
var done := true
var rng := RandomNumberGenerator.new()

func reset(emitter: Dictionary) -> void:
	definition = emitter; live.clear(); position = Vector3.ZERO
	age = 0; emitted = 0; ignited = false; visible_burst = false; done = emitter.is_empty()
	if done: previous = Vector3.ZERO; return
	var simulation: Dictionary = emitter.simulation
	previous = -Vector3(0,float(simulation.direction),0).normalized()*float(simulation.force)*.1

func particle(origin: Vector3, direction: Vector3, energy: float, lifetime: int, frames: Array, fade: bool) -> Dictionary:
	return {"position":origin,"previous":origin-direction*energy*.1,"age":0,"life":lifetime,"frames":frames,"fade":fade,"fade_time":.5+rng.randf()*.5,"alpha":1.0}

func release() -> void:
	var configurations: Array = definition.get("particles",[])
	var selected: Dictionary = configurations[rng.randi_range(0,configurations.size()-1)] if not configurations.is_empty() else {}
	for n in range(clampi(int(definition.particlesPerFrame),0,512)):
		var vector := Vector3(signed_random(),0,signed_random())
		match str(definition.simulation.shape):
			"cone": vector.y = -(rng.randf()+1)
			"sphere": vector.y = signed_random()
		vector = vector.normalized()
		var lifetime := floori(rng.randf()*float(selected.get("lifeTime",20))+10)
		live.append(particle(position,vector,float(definition.simulation.energy),lifetime,selected.get("frames",[]),bool(selected.get("fade",false))))
		emitted += 1

func signed_random() -> float:
	var sign_value := 1.0 if rng.randf() < .5 else -1.0
	return sign_value*rng.randf()

func integrate(current: Vector3, last: Vector3) -> Vector3:
	var friction := float(definition.simulation.airFriction)
	return (2.0-friction)*current-(1.0-friction)*last+Vector3(0,float(definition.simulation.gravity)*.01,0)

func step() -> void:
	if done: return
	visible_burst = ignited
	age += 1
	var maximum := clampi(int(definition.maxNumParticles),0,4096)
	var fuse := int(definition.fuseTime)
	if age == fuse:
		ignited = true
		if emitted < maximum and age > 1: release()
	if age <= fuse or emitted < maximum:
		var next := integrate(position,previous); previous = position; position = next
	for item in live:
		item.age += 1
		var next := integrate(item.position,item.previous); item.previous = item.position; item.position = next
		if item.fade and float(item.age)/float(item.life) > float(item.fade_time): item.alpha = maxf(0,float(item.life-item.age)/(float(item.life)*(1.0-float(item.fade_time))))
	live = live.filter(func(item):return item.position.y <= 10 and int(item.age) <= int(item.life))
	if age > fuse and emitted < maximum and age % maxi(1,int(definition.get("burstPulse",1))) == 0: release()
	if visible_burst and live.is_empty(): done = true
