extends RefCounted
## The installed Nitro sequencer groups 2-second bars into whole rounded
## sample loops per channel. Silence occupies its bars without a voice.
const MAX_CHANNELS := 8
const MAX_RUNS := 2048
const MAX_SECONDS := 7200

static func compile(track: String, duration: Callable) -> Dictionary:
	var fields := track.split(":")
	if fields.size()>2 and fields[-1].begins_with("meta"):fields.remove_at(fields.size()-1)
	if fields.size()%2!=0 or fields.size()<2 or fields.size()>MAX_CHANNELS*2:return {"error":"invalid_trax_channels"}
	var channels: Array = []
	var duration_seconds := 0
	var run_count := 0
	var missing: Array = []
	for index in range(0,fields.size(),2):
		if not fields[index].is_valid_int():return {"error":"invalid_trax_channel"}
		var lane: Array = []
		var start := 0
		for item in fields[index+1].split(";",false):
			run_count += 1
			var values := item.split(",")
			if run_count>MAX_RUNS or values.size()!=2 or not values[0].is_valid_int() or not values[1].is_valid_int():return {"error":"invalid_trax_run"}
			var id := int(values[0])
			var bars := int(values[1])
			if id<-1 or id>2147483647 or bars<0 or bars>MAX_SECONDS/2:return {"error":"invalid_trax_run"}
			if bars==0:continue
			var actual: float = float(duration.call(id)) if id>0 else 0.0
			if not is_finite(actual) or actual>MAX_SECONDS:return {"error":"invalid_trax_sample"}
			if id>0 and actual<=0 and not missing.has(id):missing.append(id)
			var cycle := maxi(1,ceili(actual))
			var end := start+ceili(2.0*float(bars)/float(cycle))*cycle
			if end>MAX_SECONDS:return {"error":"trax_duration_limit"}
			lane.append({"id":id,"start":start,"end":end,"period":cycle,"duration":actual})
			start = end
		duration_seconds = maxi(duration_seconds,start)
		channels.append(lane)
	if duration_seconds==0:return {"error":"empty_trax_track"}
	return {"channels":channels,"duration":duration_seconds,"missing":missing}
