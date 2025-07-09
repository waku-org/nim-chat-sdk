import db_connector/db_sqlite
import chat_sdk/migration

proc main() =
  let db = open("test.db", "", "", "")
  try:
    runMigrations(db)
  finally:
    db.close()

when isMainModule:
  main()