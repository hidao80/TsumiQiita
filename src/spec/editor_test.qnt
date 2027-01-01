/** editor.qnt のテスト */
module editor_test {
  import editor.* from "./editor"

  pure val A = "a.md"
  pure val B = "b.md"
  pure val OK: Set[Path] = Set()

  /** 待っている処理のうち、tid が一致するものを取り出す */
  def taskOf(id: int): Task = s.tasks.filter(task =>
    match task {
      | OpenQueued(t) => t.tid == id
      | OpenFlushed(t) => t.tid == id
      | OpenLoaded(t) => t.tid == id
      | PostQueued(t) => t.tid == id
      | PostFlushed(t) => t.tid == id
      | PostReplied(t) => t.tid == id
      | WriteBackLoaded(t) => t.tid == id
    }).getOnlyElement()

  /** 順番が来たファイル切替を最後まで進める */
  action finishOpen(id: int, failing: Set[Path]): bool =
    openFlush(taskOf(id), failing).then(openRead(taskOf(id))).then(openApply(taskOf(id)))

  run switchSavesPreviousFileTest =
    init
      .then(edit)
      .then(openStart(B))
      .then(finishOpen(0, OK))
      .expect(s.currentFile == B and s.disk.get(A).edits == Set(1))

  run secondPostUpdatesArticleTest =
    init
      .then(postStart)
      .then(postFlush(taskOf(0), OK))
      .then(postSend(taskOf(0)))
      .then(replyInEditor(taskOf(0), OK))
      .then(postStart)
      .then(postFlush(taskOf(1), OK))
      .then(postSend(taskOf(1)))
      .then(postDone(taskOf(1)))
      .expect(s.disk.get(A).id == 1 and s.articles.keys() == Set(1))

  /** 投稿中に編集しても、編集と記事idの両方が保存される */
  run editWhilePostingTest =
    init
      .then(postStart)
      .then(postFlush(taskOf(0), OK))
      .then(postSend(taskOf(0)))
      .then(edit)
      .then(replyInEditor(taskOf(0), OK))
      .expect(s.disk.get(A) == { owner: A, edits: Set(1), id: 1 })

  /** 投稿中に別のファイルへ切り替えても、元のファイルに記事idが書かれる */
  run switchWhilePostingTest =
    init
      .then(postStart)
      .then(postFlush(taskOf(0), OK))
      .then(postSend(taskOf(0)))
      .then(openStart(B))
      .then(finishOpen(1, OK))
      .then(replyOnDisk(taskOf(0)))
      .then(writeBack(taskOf(0), OK))
      .expect(s.disk.get(A).id == 1 and s.disk.get(B).id == NO_ID)

  /** 投稿が終わるまで、次の投稿は始まらない */
  run doublePostIsBlockedTest =
    init
      .then(postStart)
      .then(postStart.fail())

  /** 記事idの保存に失敗しても、次の投稿の前に保存し直して更新（PATCH）にする */
  run idSaveIsRetriedTest =
    init
      .then(postStart)
      .then(postFlush(taskOf(0), OK))
      .then(postSend(taskOf(0)))
      .then(replyInEditor(taskOf(0), Set(A)))
      .expect(s.disk.get(A).id == NO_ID)
      .then(postStart)
      .then(postFlush(taskOf(1), OK))
      .then(postSend(taskOf(1)))
      .expect(s.articles.keys() == Set(1) and s.disk.get(A).id == 1)

  /** 保存に失敗したら、古い内容を投稿せずに中止する */
  run postAbortsOnSaveFailureTest =
    init
      .then(edit)
      .then(postStart)
      .then(postFlush(taskOf(0), Set(A)))
      .expect(s.tasks == Set() and s.articles == Map() and noLostEdit)

  /** 切替先の読み込み中に元のファイルを編集し、切替後すぐに編集しても、両方が保存される */
  run editWhileOpeningTest =
    init
      .then(openStart(B))
      .then(openFlush(taskOf(0), OK))
      .then(openRead(taskOf(0)))
      .then(edit)
      .then(openApply(taskOf(0)))
      .then(edit)
      .then(autosave(OK))
      .expect(s.disk.get(A).edits == Set(1) and s.disk.get(B).edits == Set(2))

  /** 保存に失敗したまま切り替えても、開き直すと編集が残っている */
  run switchAfterSaveFailureTest =
    init
      .then(edit)
      .then(autosave(Set(A)))
      .then(openStart(B))
      .then(finishOpen(0, Set(A)))
      .then(openStart(A))
      .then(finishOpen(1, Set(A)))
      .expect(s.text.edits == Set(1) and s.disk.get(A).edits == Set())

  /** 元のファイルを開き直す途中には記事idを書き戻さず、開いた後にエディターへ書き戻す */
  run reopenKeepsIdTest =
    init
      .then(postStart)
      .then(postFlush(taskOf(0), OK))
      .then(postSend(taskOf(0)))
      .then(openStart(B))
      .then(finishOpen(1, OK))
      .then(openStart(A))
      .then(openFlush(taskOf(2), OK))
      .then(openRead(taskOf(2)))
      .expect(isLocked(s)) // この間は書き戻しを始められない
      .then(openApply(taskOf(2)))
      .then(replyInEditor(taskOf(0), OK))
      .then(edit)
      .then(autosave(OK))
      .expect(s.disk.get(A) == { owner: A, edits: Set(1), id: 1 })
}
