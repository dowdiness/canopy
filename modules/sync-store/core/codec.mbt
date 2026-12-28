///|
pub fn Record::encode(self : Self) -> String {
  @json.ToJson::to_json(self).stringify()
}

///|
pub fn Record::decode(raw : String) -> Record raise {
  @json.from_json(@json.parse(raw))
}
