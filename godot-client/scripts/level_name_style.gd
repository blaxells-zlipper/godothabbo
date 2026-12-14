extends RefCounted
## The original UsernameTalkEvent applies structured name runs. Display data
## stays separate from the username used for identity and commands.
static func runs(username: String,style: Dictionary,fallback: Color) -> Array:
	var result: Array = []
	var level := str(style.get("levelPrefix",""))
	if not level.is_empty():result.append({"text":level,"color":fallback})
	var rank: Dictionary = style.get("rank",{})
	if not rank.is_empty():
		result.append({"text":"[","color":fallback})
		result.append({"text":str(rank.text),"color":Color.from_string(str(rank.color),fallback)})
		result.append({"text":"] ","color":fallback})
	var tint: Dictionary = style.get("tint",{})
	var primary := Color.from_string(str(tint.get("color1","")),fallback)
	var secondary := Color.from_string(str(tint.get("color2","")),primary)
	var prefix := str(style.get("prefix",""))
	if not prefix.is_empty():result.append({"text":prefix+" ","color":primary})
	var mode := str(tint.get("type","none"))
	if mode=="none":
		result.append({"text":username,"color":primary});return result
	for index in username.length():
		var color := primary
		match mode:
			"first":color = primary if index==0 else secondary
			"even":color = secondary if index%2==0 else primary
			"half":color = primary if index<floori(username.length()/2.0) else secondary
			"gradient":
				var next := primary.lerp(secondary,float(index)/float(username.length()))
				color = Color8(floori(next.r*255.0),floori(next.g*255.0),floori(next.b*255.0))
		result.append({"text":username[index],"color":color})
	return result

static func plain(username: String,style: Dictionary) -> String:
	return "".join(runs(username,style,Color.WHITE).map(func(segment):return str(segment.text)))
