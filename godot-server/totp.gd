extends RefCounted
## Compatibility with the installed GoogleAuthenticator.php. Its decoder pads
## the last eight-character group to five bytes, including padded secrets.
const ALPHABET := "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"

static func decode(secret: String) -> Variant:
	if secret.is_empty(): return null
	var padding := secret.count("=")
	if padding not in [0,1,3,4,6]: return null
	if padding > 0 and not secret.ends_with("=".repeat(padding)): return null
	var text := secret.replace("=","")
	for character in text:
		if not character in ALPHABET: return null
	var result := PackedByteArray()
	for offset in range(0,text.length(),8):
		var bits := 0
		for index in range(8): bits = (bits<<5) | (ALPHABET.find(text[offset+index]) if offset+index < text.length() else 0)
		for index in range(5): result.append((bits >> ((4-index)*8))&255)
	return result

static func code(secret: String, counter: int) -> String:
	var key = decode(secret)
	if key == null: return ""
	var message := PackedByteArray([0,0,0,0])
	for index in range(4): message.append((counter >> ((3-index)*8))&255)
	var digest := Crypto.new().hmac_digest(HashingContext.HASH_SHA1,key,message)
	var offset := int(digest[-1])&15
	var value := ((int(digest[offset])&127)<<24)|(int(digest[offset+1])<<16)|(int(digest[offset+2])<<8)|int(digest[offset+3])
	return "%06d" % (value%1000000)

static func verify(secret: String, input: String, now: int) -> bool:
	if input.to_utf8_buffer().size() != 6 or decode(secret) == null: return false
	for delta in range(-2,3):
		var expected := code(secret,int(floor(float(now)/30.0))+delta)
		if Crypto.new().constant_time_compare(expected.to_utf8_buffer(),input.to_utf8_buffer()): return true
	return false
