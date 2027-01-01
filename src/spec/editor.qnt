/**
 * 編集・自動保存・ファイル切替・投稿・記事idの書き戻し（renderer/App.tsx）のモデル。
 * 画面のJSは単一スレッドだが、await のたびに他の操作が割り込める。その割り込みで編集や記事idが失われないかを調べる。
 *
 * ソースとの対応:
 *   edit                                             onEdit
 *   autosave                                         3秒後の自動保存（exclusive(flush)）
 *   openStart → openFlush → openRead → openApply     openMarkdownFile（順番待ち → flush → readFile → setText）
 *   postStart → postFlush → postSend / postFail      postCurrentFile（順番待ち → flush → readFile → postItem）
 *   postDone                                         postCurrentFile（更新（PATCH）の応答）
 *   replyInEditor                                    writeBackItemId（投稿したファイルを開いている場合）
 *   replyOnDisk → writeBack                          writeBackItemId（別のファイルを開いている場合）
 *   isLocked / isPosting                             exclusive（fileQueue） / posting
 *
 * 前提:
 *   - read_file / write_file は同期コマンドなので、呼び出した順にディスクへ反映される。呼び出しと反映は1ステップとし、
 *     結果を受け取った後の処理を別のステップにする。
 *   - 順番待ちの処理は、待った順ではなく任意の順に始まるものとする（実際より広い範囲を調べる）。
 *   - flush の書き込みは、ファイルごとに成功も失敗もする。
 *   - 内容は「含まれる編集の集合」と「記事id」だけに抽象化する。利用者は記事idを手で書き換えない。
 *
 * 対象外:
 *   - 設定・トークン・旧版からの移行、記事ヘッダーの解析と検証、新規作成、アプリの終了、外部エディターでの変更
 *   - 投稿は届いたが応答を受け取れなかった場合（もう一度投稿すると記事が2件できる）
 *   - readFile の失敗、画面のメッセージ
 *
 * 更新の目安: App.tsx の上記の関数で、await の位置や exclusive・pending・posting の扱いを変えたら、このモデルも見直す。
 */
module editor {
  type Path = str

  /** ファイルの内容。owner は元のファイル、edits は含まれる編集の番号、id は記事id（NO_ID なら未投稿） */
  type Content = { owner: Path, edits: Set[int], id: int }

  /** 順番待ち、または await で中断している処理。tid は同じ処理を複数実行したときの区別 */
  type Task =
    | OpenQueued({ tid: int, path: Path })
    | OpenFlushed({ tid: int, path: Path })
    | OpenLoaded({ tid: int, path: Path, content: Content })
    | PostQueued({ tid: int, path: Path })
    | PostFlushed({ tid: int, path: Path })
    | PostReplied({ tid: int, path: Path, id: int, isNew: bool })
    | WriteBackLoaded({ tid: int, path: Path, id: int, content: Content })

  type State = {
    disk: Path -> Content,
    currentFile: Path,
    text: Content,
    pending: Path -> Content, // 未保存の内容（保存先ごと）
    tasks: Set[Task],
    nextTid: int,
    // 以下は検証用の記録（アプリには無い）
    typed: Path -> Set[int], // 利用者が入力した編集
    nextEdit: int,
    articles: int -> Path, // Qiitaに新規投稿された記事と、投稿元のファイル
    idWritten: Set[Path], // 記事idをディスクに書き込んだことがあるファイル
  }

  pure val PATHS: Set[Path] = Set("a.md", "b.md")
  pure val FIRST: Path = "a.md"
  pure val NO_ID: int = 0

  var s: State

  // ---- 操作できる条件 ----

  /** exclusive の中で実行中の処理があるか */
  pure def isLocked(st: State): bool = st.tasks.exists(task =>
    match task {
      | OpenFlushed(_) => true
      | OpenLoaded(_) => true
      | PostFlushed(_) => true
      | WriteBackLoaded(_) => true
      | _ => false
    })

  pure def isPosting(st: State): bool = st.tasks.exists(task =>
    match task {
      | PostQueued(_) => true
      | PostFlushed(_) => true
      | PostReplied(_) => true
      | WriteBackLoaded(_) => true
      | _ => false
    })

  // ---- 更新の計算 ----

  pure def emptyContent(path: Path): Content = { owner: path, edits: Set(), id: NO_ID }

  /** setItemId：既に記事idがあれば変更しない */
  pure def setItemId(content: Content, id: int): Content =
    if (content.id == NO_ID) { ...content, id: id } else content

  /** 未保存の内容があればそれを、無ければ saved を返す */
  pure def pendingOr(st: State, path: Path, saved: Content): Content =
    if (st.pending.keys().contains(path)) st.pending.get(path) else saved

  /** failing に含まれるファイルの書き込みは失敗し、pending に残る */
  pure def flush(st: State, failing: Set[Path]): State = {
    val saved = st.pending.keys().exclude(failing)
    {
      ...st,
      disk: PATHS.mapBy(p => if (saved.contains(p)) st.pending.get(p) else st.disk.get(p)),
      pending: st.pending.keys().intersect(failing).mapBy(p => st.pending.get(p)),
      idWritten: st.idWritten.union(saved.filter(p => st.pending.get(p).id != NO_ID)),
    }
  }

  pure def applyEdit(st: State): State = {
    val path = st.currentFile
    val content = { ...st.text, edits: st.text.edits.union(Set(st.nextEdit)) }
    {
      ...st,
      text: content,
      pending: st.pending.put(path, content),
      typed: st.typed.setBy(path, old => old.union(Set(st.nextEdit))),
      nextEdit: st.nextEdit + 1,
    }
  }

  pure def addTask(st: State, task: Task): State =
    { ...st, tasks: st.tasks.union(Set(task)), nextTid: st.nextTid + 1 }

  pure def removeTask(st: State, task: Task): State =
    { ...st, tasks: st.tasks.exclude(Set(task)) }

  pure def replaceTask(st: State, before: Task, after: Task): State =
    { ...st, tasks: st.tasks.exclude(Set(before)).union(Set(after)) }

  /** 保存に失敗したら投稿を中止する */
  pure def applyPostFlush(st: State, task: Task, tid: int, path: Path, failing: Set[Path]): State = {
    val flushed = flush(st, failing)
    if (flushed.pending.keys().contains(path)) removeTask(flushed, task)
    else replaceTask(flushed, task, PostFlushed({ tid: tid, path: path }))
  }

  /** ディスクの内容で投稿する。記事idがあれば更新、無ければ新規投稿 */
  pure def applySend(st: State, task: Task, tid: int, path: Path): State = {
    val id = st.disk.get(path).id
    if (id != NO_ID)
      replaceTask(st, task, PostReplied({ tid: tid, path: path, id: id, isNew: false }))
    else {
      val newId = st.articles.keys().size() + 1
      {
        ...replaceTask(st, task, PostReplied({ tid: tid, path: path, id: newId, isNew: true })),
        articles: st.articles.put(newId, path),
      }
    }
  }

  /** エディターの最新の内容に記事idを追記して、すぐに保存する */
  pure def applyReplyInEditor(st: State, task: Task, path: Path, id: int, failing: Set[Path]): State = {
    val latest = setItemId(st.text, id)
    flush({ ...removeTask(st, task), text: latest, pending: st.pending.put(path, latest) }, failing)
  }

  /** 表示していないファイルの内容に記事idを追記して保存する */
  pure def applyWriteBack(st: State, task: Task, path: Path, content: Content, failing: Set[Path]): State =
    flush({ ...removeTask(st, task), pending: st.pending.put(path, content) }, failing)

  // ---- 操作 ----

  action init = s' = {
    disk: PATHS.mapBy(p => emptyContent(p)),
    currentFile: FIRST,
    text: emptyContent(FIRST),
    pending: Map(),
    tasks: Set(),
    nextTid: 0,
    typed: PATHS.mapBy(_ => Set()),
    nextEdit: 1,
    articles: Map(),
    idWritten: Set(),
  }

  action edit = s' = applyEdit(s)

  action autosave(failing: Set[Path]): bool = all {
    not(isLocked(s)),
    s.pending.keys() != Set(),
    s' = flush(s, failing),
  }

  /** 表示中のファイルのラジオボタンは選択済みのため、押しても開き直さない */
  action openStart(path: Path): bool = all {
    path != s.currentFile,
    s' = addTask(s, OpenQueued({ tid: s.nextTid, path: path })),
  }

  /** 保存に失敗しても、編集は pending に残るため切り替えを続ける */
  action openFlush(task: Task, failing: Set[Path]): bool =
    match task {
      | OpenQueued(t) => all {
          not(isLocked(s)),
          s' = replaceTask(flush(s, failing), task, OpenFlushed({ tid: t.tid, path: t.path })),
        }
      | _ => all { false, s' = s }
    }

  action openRead(task: Task): bool =
    match task {
      | OpenFlushed(t) =>
          s' = replaceTask(s, task, OpenLoaded({ tid: t.tid, path: t.path, content: s.disk.get(t.path) }))
      | _ => all { false, s' = s }
    }

  action openApply(task: Task): bool =
    match task {
      | OpenLoaded(t) =>
          s' = { ...removeTask(s, task), currentFile: t.path, text: pendingOr(s, t.path, t.content) }
      | _ => all { false, s' = s }
    }

  action postStart = all {
    not(isPosting(s)),
    s' = addTask(s, PostQueued({ tid: s.nextTid, path: s.currentFile })),
  }

  action postFlush(task: Task, failing: Set[Path]): bool =
    match task {
      | PostQueued(t) => all {
          not(isLocked(s)),
          s' = applyPostFlush(s, task, t.tid, t.path, failing),
        }
      | _ => all { false, s' = s }
    }

  action postSend(task: Task): bool =
    match task {
      | PostFlushed(t) => s' = applySend(s, task, t.tid, t.path)
      | _ => all { false, s' = s }
    }

  /** 記事ヘッダーの不備・APIのエラー・通信エラー（記事は作られていない） */
  action postFail(task: Task): bool =
    match task {
      | PostFlushed(_) => s' = removeTask(s, task)
      | _ => all { false, s' = s }
    }

  action postDone(task: Task): bool =
    match task {
      | PostReplied(t) => all { not(t.isNew), s' = removeTask(s, task) }
      | _ => all { false, s' = s }
    }

  action replyInEditor(task: Task, failing: Set[Path]): bool =
    match task {
      | PostReplied(t) => all {
          t.isNew,
          not(isLocked(s)),
          s.currentFile == t.path,
          s' = applyReplyInEditor(s, task, t.path, t.id, failing),
        }
      | _ => all { false, s' = s }
    }

  action replyOnDisk(task: Task): bool =
    match task {
      | PostReplied(t) => all {
          t.isNew,
          not(isLocked(s)),
          s.currentFile != t.path,
          s' = replaceTask(s, task, WriteBackLoaded({
            tid: t.tid, path: t.path, id: t.id, content: pendingOr(s, t.path, s.disk.get(t.path)),
          })),
        }
      | _ => all { false, s' = s }
    }

  action writeBack(task: Task, failing: Set[Path]): bool =
    match task {
      | WriteBackLoaded(t) => s' = applyWriteBack(s, task, t.path, setItemId(t.content, t.id), failing)
      | _ => all { false, s' = s }
    }

  /** 利用者の操作（自動保存を含む） */
  action userStep = {
    nondet path = PATHS.oneOf()
    nondet failing = PATHS.powerset().oneOf()
    any { edit, autosave(failing), openStart(path), postStart }
  }

  /** 待っている処理のどれか1つを進める */
  action taskStep = {
    nondet task = s.tasks.oneOf()
    nondet failing = PATHS.powerset().oneOf()
    any {
      openFlush(task, failing),
      openRead(task),
      openApply(task),
      postFlush(task, failing),
      postSend(task),
      postFail(task),
      postDone(task),
      replyInEditor(task, failing),
      replyOnDisk(task),
      writeBack(task, failing),
    }
  }

  action step = any { userStep, taskStep }

  // ---- 常に成り立つ性質 ----

  /** あるファイルの内容を、別のファイルに書き込まない */
  invariant noCrossWrite = and {
    PATHS.forall(p => s.disk.get(p).owner == p),
    s.text.owner == s.currentFile,
    s.pending.keys().forall(p => s.pending.get(p).owner == p),
  }

  /** ファイルに書かれた記事idは、そのファイルから投稿した記事のもの */
  invariant idBelongsToFile = PATHS.forall(p => {
    val id = s.disk.get(p).id
    id == NO_ID or (s.articles.keys().contains(id) and s.articles.get(id) == p)
  })

  /** 入力した編集は、ディスクか未保存の内容に残っている */
  invariant noLostEdit = PATHS.forall(p =>
    s.typed.get(p).subseteq(pendingOr(s, p, s.disk.get(p)).edits))

  /** 1つのファイルから新規投稿される記事は1件まで */
  invariant noDuplicateArticle =
    PATHS.forall(p => s.articles.keys().filter(id => s.articles.get(id) == p).size() <= 1)

  /** 一度ディスクに書き込んだ記事idは消えない */
  invariant idNotErased = s.idWritten.forall(p => s.disk.get(p).id != NO_ID)

  // ---- 到達できることの確認 ----

  observation editSaved = PATHS.exists(p => s.disk.get(p).edits != Set())
  observation fileSwitched = s.currentFile != FIRST
  observation articleUpdated = s.tasks.exists(task =>
    match task {
      | PostReplied(t) => not(t.isNew)
      | _ => false
    })
  observation writingBackOnDisk = s.tasks.exists(task =>
    match task {
      | WriteBackLoaded(_) => true
      | _ => false
    })
  observation idSaved = s.idWritten != Set()
  /** 保存に失敗した（または切替中に編集した）ファイルから、別のファイルへ切り替えた */
  observation pendingInBackground = s.pending.keys().exists(p => p != s.currentFile)
  /** 記事idの保存に失敗し、未保存の内容にだけ残っている */
  observation idSaveFailed = s.pending.keys().exists(p =>
    s.pending.get(p).id != NO_ID and s.disk.get(p).id == NO_ID)
}
