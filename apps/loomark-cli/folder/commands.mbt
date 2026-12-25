///|
/// Make a folder and the account the same. The result is complete even when the
/// run could not finish.
pub async fn sync(
  place : String,
  start~ : Bool,
  credentials : @account.CredentialsFile,
  folders : SyncedFolders,
) -> (Map[String, Json], Map[String, Json]?) {
  let report = Report()
  let found : Map[String, Json] = Map([])
  let error = try {
    @account.within_time_limit(() => {
      let place = real_folder(place)
      found["folder"] = Json(place)
      let connection = @account.connect(credentials)
      let mark = {
        server: connection.server.value(),
        account: connection.account,
      }
      folders.take_turn(() => {
        let known = if start {
          Some(folders.start(place, mark))
        } else {
          folders.around(place)
        }
        guard known is Some((folder, records)) else {
          report.attention.push(
            introduce(place, Server(connection), folders.all()),
          )
          return
        }
        found["folder"] = Json(folder.path)
        folder.check(mark)
        guard synchronize(
          LocalFolder::{ path: folder.path, records, },
          Server(connection),
          can_send=connection.can_send,
          report,
        ) else {
          raise failure(
            "changed_while_syncing",
            "run loomark sync again",
            retryable=true,
          )
        }
        save({ ..folder, synced_at: Some(@env.now().to_double()), }, records)
      })
    })
    None
  } catch {
    Failed(error) => Some(error)
    @account.Failed(problem) => Some(problem.explain())
    @os_error.OSError(_) as error => {
      let Failed(error) = failure(
        "file_error",
        "remove the cause in `detail`, then run loomark sync again",
        detail=error.to_string(),
      )
      Some(error)
    }
    error => raise error
  }
  found.merge_in_place(report.found())
  (found, error)
}

///|
async fn real_folder(place : String) -> String {
  let path = @fs.realpath(place) catch {
    @os_error.OSError(_) as error =>
      raise failure(
        "no_such_folder",
        "name a folder that exists",
        path=place,
        detail=error.to_string(),
      )
    error => raise error
  }
  guard @fs.kind(path) is Directory else {
    raise failure("not_a_folder", "name a folder, not a file", path=place)
  }
  path
}

///|
/// What syncing a folder for the first time would do. Nothing is sent before a
/// person has seen it.
async fn introduce(
  place : String,
  cloud : &Cloud,
  synced : Array[(SyncedFolder, String)],
) -> Json {
  let contents = (LocalFolder::{ path: place, records: "", } : &Folder).contents()
  let files = contents.texts
    .keys()
    .filter(path => !is_recovery(path) && !contents.ignored.covers(path))
    .collect()
  let documents = cloud
    .list()
    .iter()
    .filter(entry => entry is Present(_, _, _, _))
    .count()
  {
    "code": "new_folder",
    "path": Json(place),
    "files_to_send": Json(files),
    "documents_to_receive": Json(documents),
    "synced_folders": Json(synced.map(folder => folder.0.path)),
    "next": Json(
      "nothing was sent or received. Show this to the person, and only if they agree run \{start_command(place)}. .loomarkignore in the folder keeps files out",
    ),
  }
}

///|
/// The Markdown files under a folder, and how each stands to what was last
/// synced. This never uses the network.
pub async fn list(
  place : String,
  folders : SyncedFolders?,
) -> Map[String, Json] {
  let place = real_folder(place)
  let known = match folders {
    None => None
    Some(folders) => folders.around(place)
  }
  guard known is Some((folder, records)) else {
    let contents = (LocalFolder::{ path: place, records: "", } : &Folder).contents()
    return {
      "folder": Json(place),
      "documents": Json::array(
        contents.texts
        .iter()
        .map(file => {
          let json : Json = {
            "path": Json(file.0),
            "title": Json(heading(file.1)),
          }
          json
        })
        .collect(),
      ),
    }
  }
  let here = LocalFolder::{ path: folder.path, records, }
  let documents = states(here)
    .iter()
    .filter(state => is_inside(here.full(state.path), place))
    .map(state => state.describe())
    .collect()
  let found : Map[String, Json] = { "folder": Json(folder.path) }
  if folder.synced_at is Some(at) {
    found["synced_at"] = Json(time_text(at))
  }
  found["documents"] = Json::array(documents)
  found
}

///|
priv struct FileReport {
  path : String
  state : String
  text : String?
  recovery : Json?
}

///|
fn FileReport::describe(self : FileReport) -> Json {
  let json : Map[String, Json] = { "path": Json(self.path) }
  if self.text is Some(text) {
    json["title"] = Json(heading(text))
  }
  json["state"] = Json(self.state)
  if self.recovery is Some({ "path": note, "changes": changes, .. }) {
    json["of"] = note
    json["changes"] = changes
  }
  Json::object(json)
}

///|
/// Every file and every linked document, in the order of their paths.
async fn states(folder : LocalFolder) -> Array[FileReport] {
  let contents = (folder : &Folder).contents()
  let documents = (folder : &Folder).documents()
  let states : Map[String, FileReport] = Map([])
  for path, text in contents.texts {
    let recovery = if is_recovery(path) {
      Some(describe_recovery(path, text, documents.iter()))
    } else {
      None
    }
    let state = if recovery is Some(_) { "recovery" } else { "new" }
    states[path] = { path, state, text: Some(text), recovery, }
  }
  for path, reason in contents.unusable {
    if reason == "not_utf8" {
      states[path] = { path, state: "blocked", text: None, recovery: None, }
    }
  }
  for document in documents {
    let path = document.path
    let (state, text) = match contents.state_of(path) {
      Missing => ("deleted", None)
      Unusable(_) => ("blocked", None)
      Text(text) =>
        (
          if document.agreed.map(agreed => agreed.text) == Some(text) {
            "synced"
          } else {
            "changed"
          },
          Some(text),
        )
    }
    states[path] = { path, state, text, recovery: None, }
  }
  let sorted = states
    .values()
    .map(state => {
      if state.recovery is None && contents.ignored.covers(state.path) {
        { ..state, state: "ignored", }
      } else {
        state
      }
    })
    .collect()
  sorted.sort_by((a, b) => a.path.lexical_compare(b.path))
  sorted
}

///|
/// Every folder this device syncs, and how many of its files wait to be sent.
pub async fn SyncedFolders::describe(self : SyncedFolders) -> Array[Json] {
  let folders = []
  for known in self.all() {
    let (folder, records) = known
    let json : Map[String, Json] = { "path": Json(folder.path) }
    if folder.synced_at is Some(at) {
      json["synced_at"] = Json(time_text(at))
    }
    try {
      let unsent = states(LocalFolder::{ path: folder.path, records, })
        .iter()
        .filter(state => state.state is ("new" | "changed" | "deleted"))
        .count()
      json["unsent"] = Json(unsent)
    } catch {
      Failed(error) => json["error"] = Json::object(error)
      error => raise error
    }
    folders.push(Json::object(json))
  }
  folders
}

///|
fn time_text(milliseconds : Double) -> String raise {
  let time = @time.unix((milliseconds / 1000.0).to_int64())
  "\{time.to_plain_date_time()}Z"
}
