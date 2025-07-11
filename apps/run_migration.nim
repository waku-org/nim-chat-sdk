import db_connector/db_sqlite
import chat_sdk/migration

proc main() =
  let db = open("test.db", "", "", "")
  defer:
    db.close()
  
  runMigrations(db)

when isMainModule:
  main()