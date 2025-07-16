{.used.}

import testutils/unittests
import ../ratelimit/ratelimit
import ../ratelimit/store/memory
import chronos
import strutils

# Implement the Serializable concept for string
proc toBytes*(s: string): seq[byte] =
  cast[seq[byte]](s)

suite "Queue RateLimitManager":
  setup:
    var sentMessages: seq[tuple[msgId: string, msg: string]]
    var senderCallCount: int = 0

    # Create a mock sender
    proc mockSender(
        msgs: seq[tuple[msgId: string, msg: string]]
    ): Future[void] {.async.} =
      senderCallCount.inc()
      for msg in msgs:
        sentMessages.add(msg)
      await sleepAsync(chronos.milliseconds(10))

  asyncTest "sendOrEnqueue - immediate send when capacity available":
    ## Given
    let store: MemoryRateLimitStore = MemoryRateLimitStore.new()
    let manager = await newRateLimitManager[string, MemoryRateLimitStore](
      store, mockSender, capacity = 10, duration = chronos.milliseconds(100)
    )
    let testMsg = "Hello World"

    ## When
    let res = await manager.sendOrEnqueue(@[("msg1", testMsg)], Critical)

    ## Then
    check:
      res == PassedToSender
      senderCallCount == 1
      sentMessages.len == 1
      sentMessages[0].msgId == "msg1"
      sentMessages[0].msg == "Hello World"

  asyncTest "sendOrEnqueue - multiple messages":
    ## Given
    let store = MemoryRateLimitStore.new()
    let manager = await newRateLimitManager[string, MemoryRateLimitStore](
      store, mockSender, capacity = 10, duration = chronos.milliseconds(100)
    )

    ## When
    let res =
      await manager.sendOrEnqueue(@[("msg1", "First"), ("msg2", "Second")], Normal)

    ## Then
    check:
      res == PassedToSender
      senderCallCount == 1
      sentMessages.len == 2
      sentMessages[0].msgId == "msg1"
      sentMessages[0].msg == "First"
      sentMessages[1].msgId == "msg2"
      sentMessages[1].msg == "Second"

  asyncTest "start and stop - basic functionality":
    ## Given
    let store = MemoryRateLimitStore.new()
    let manager = await newRateLimitManager[string, MemoryRateLimitStore](
      store,
      mockSender,
      capacity = 10,
      duration = chronos.milliseconds(100),
      sleepDuration = chronos.milliseconds(50),
    )

    ## When - start the manager
    let startFut = manager.start()

    # Give it some time to start
    await sleepAsync(chronos.milliseconds(20))

    ## Then - manager should be running (check via string representation)
    check:
      "running: true" in $manager
      not startFut.finished() # should still be running

    ## When - stop the manager
    manager.stop()

    # Give it time to stop (should happen within one sleep cycle)
    await sleepAsync(chronos.milliseconds(60))

    ## Then - manager should be stopped
    check:
      "running: false" in $manager
      startFut.finished() # should have completed

  asyncTest "start and stop - drop large batch":
    ## Given
    let store = MemoryRateLimitStore.new()
    let manager = await newRateLimitManager[string, MemoryRateLimitStore](
      store,
      mockSender,
      capacity = 2,
      duration = chronos.milliseconds(100),
      sleepDuration = chronos.milliseconds(30),
    )

    let largeBatch1 = @[("msg1", "First"), ("msg2", "Second"), ("msg3", "Third")]
    let largeBatch2 = @[("msg4", "Fourth"), ("msg5", "Fifth")]

    discard await manager.sendOrEnqueue(largeBatch1, Normal)
    discard await manager.sendOrEnqueue(largeBatch2, Critical)

  asyncTest "enqueue - enqueue critical only when exceeded":
    ## Given
    let store = MemoryRateLimitStore.new()
    let manager = await newRateLimitManager[string, MemoryRateLimitStore](
      store,
      mockSender,
      capacity = 10,
      duration = chronos.milliseconds(100),
      sleepDuration = chronos.milliseconds(100),
    )
    var now = Moment.now()
    let startFut = manager.start(
      nowProvider = proc(): Moment =
        now
    )

    let r1 = await manager.sendOrEnqueue(@[("msg1", "1")], Critical, now)
    let r2 = await manager.sendOrEnqueue(@[("msg2", "2")], Critical, now)
    let r3 = await manager.sendOrEnqueue(@[("msg3", "3")], Critical, now)
    let r4 = await manager.sendOrEnqueue(@[("msg4", "4")], Critical, now)
    let r5 = await manager.sendOrEnqueue(@[("msg5", "5")], Critical, now)
    let r6 = await manager.sendOrEnqueue(@[("msg6", "6")], Critical, now)
    let r7 = await manager.sendOrEnqueue(@[("msg7", "7")], Critical, now)
    let r8 = await manager.sendOrEnqueue(@[("msg8", "8")], Critical, now)
    let r9 = await manager.sendOrEnqueue(@[("msg9", "9")], Critical, now)
    let r10 = await manager.sendOrEnqueue(@[("msg10", "10")], Critical, now)
    # will enqueue to critical queue
    let r11 = await manager.sendOrEnqueue(@[("msg11", "11")], Critical, now)

    check:
      r1 == PassedToSender
      r2 == PassedToSender
      r3 == PassedToSender
      r4 == PassedToSender
      r5 == PassedToSender
      r6 == PassedToSender
      r7 == PassedToSender
      r8 == PassedToSender
      r9 == PassedToSender
      r10 == PassedToSender
      r11 == Enqueued

    let (critical, normal) = manager.getEnqueued()
    check:
      critical.len == 1
      normal.len == 0
      critical[0].msgId == "msg11"

    # Give it time to stop
    manager.stop()
    await sleepAsync(chronos.milliseconds(150))
    ## Then - should be stopped
    check:
      "running: false" in $manager
      startFut.finished()

  asyncTest "enqueue - enqueue normal on 70% capacity":
    ## Given
    let store = MemoryRateLimitStore.new()
    let manager = await newRateLimitManager[string, MemoryRateLimitStore](
      store,
      mockSender,
      capacity = 10,
      duration = chronos.milliseconds(100),
      sleepDuration = chronos.milliseconds(100),
    )
    var now = Moment.now()
    let startFut = manager.start(
      nowProvider = proc(): Moment =
        now
    )

    let r1 = await manager.sendOrEnqueue(@[("msg1", "1")], Normal, now)
    let r2 = await manager.sendOrEnqueue(@[("msg2", "2")], Normal, now)
    let r3 = await manager.sendOrEnqueue(@[("msg3", "3")], Normal, now)
    let r4 = await manager.sendOrEnqueue(@[("msg4", "4")], Normal, now)
    let r5 = await manager.sendOrEnqueue(@[("msg5", "5")], Normal, now)
    let r6 = await manager.sendOrEnqueue(@[("msg6", "6")], Normal, now)
    let r7 = await manager.sendOrEnqueue(@[("msg7", "7")], Normal, now)
    let r8 = await manager.sendOrEnqueue(@[("msg8", "8")], Normal, now)
    let r9 = await manager.sendOrEnqueue(@[("msg9", "9")], Normal, now)
    let r10 = await manager.sendOrEnqueue(@[("msg10", "10")], Normal, now)
    let r11 = await manager.sendOrEnqueue(@[("msg11", "11")], Critical, now)
    let r12 = await manager.sendOrEnqueue(@[("msg12", "12")], Optional, now)

    check:
      r1 == PassedToSender
      r2 == PassedToSender
      r3 == PassedToSender
      r4 == PassedToSender
      r5 == PassedToSender
      r6 == PassedToSender
      r7 == PassedToSender
      r8 == Enqueued
      r9 == Enqueued
      r10 == Enqueued
      r11 == PassedToSender
      r12 == Dropped

    let (critical, normal) = manager.getEnqueued()
    check:
      critical.len == 0
      normal.len == 3
      normal[0].msgId == "msg8"
      normal[1].msgId == "msg9"
      normal[2].msgId == "msg10"

    # Give it time to stop
    manager.stop()
    await sleepAsync(chronos.milliseconds(150))
    ## Then - should be stopped
    check:
      "running: false" in $manager
      startFut.finished()

  asyncTest "enqueue - process queued messages":
    ## Given
    let store = MemoryRateLimitStore.new()
    let manager = await newRateLimitManager[string, MemoryRateLimitStore](
      store,
      mockSender,
      capacity = 10,
      duration = chronos.milliseconds(200),
      sleepDuration = chronos.milliseconds(200),
    )
    type MomentRef = ref object
      value: Moment

    var now = Moment.now()
    var nowRef = MomentRef(value: now)
    let startFut = manager.start(
      nowProvider = proc(): Moment =
        return nowRef.value
    )

    let r1 = await manager.sendOrEnqueue(@[("1", "val_1")], Normal, now)
    let r2 = await manager.sendOrEnqueue(@[("2", "val_2")], Normal, now)
    let r3 = await manager.sendOrEnqueue(@[("3", "val_3")], Normal, now)
    let r4 = await manager.sendOrEnqueue(@[("4", "val_4")], Normal, now)
    let r5 = await manager.sendOrEnqueue(@[("5", "val_5")], Normal, now)
    let r6 = await manager.sendOrEnqueue(@[("6", "val_6")], Normal, now)
    let r7 = await manager.sendOrEnqueue(@[("7", "val_7")], Normal, now)
    let r8 = await manager.sendOrEnqueue(@[("8", "val_8")], Normal, now)
    let r9 = await manager.sendOrEnqueue(@[("9", "val_9")], Normal, now)
    let r10 = await manager.sendOrEnqueue(@[("10", "val_10")], Normal, now)
    let r11 = await manager.sendOrEnqueue(@[("11", "val_11")], Critical, now)
    let r12 = await manager.sendOrEnqueue(@[("12", "val_12")], Optional, now)
    let r13 = await manager.sendOrEnqueue(@[("13", "val_13")], Critical, now)
    let r14 = await manager.sendOrEnqueue(@[("14", "val_14")], Critical, now)
    let r15 = await manager.sendOrEnqueue(@[("15", "val_15")], Critical, now)

    check:
      r1 == PassedToSender
      r2 == PassedToSender
      r3 == PassedToSender
      r4 == PassedToSender
      r5 == PassedToSender
      r6 == PassedToSender
      r7 == PassedToSender
      r8 == Enqueued
      r9 == Enqueued
      r10 == Enqueued
      r11 == PassedToSender
      r12 == Dropped
      r13 == PassedToSender
      r14 == PassedToSender
      r15 == Enqueued

    var (critical, normal) = manager.getEnqueued()
    check:
      critical.len == 1
      normal.len == 3
      normal[0].msgId == "8"
      normal[1].msgId == "9"
      normal[2].msgId == "10"
      critical[0].msgId == "15"

    nowRef.value = now + chronos.milliseconds(250)
    await sleepAsync(chronos.milliseconds(250))

    (critical, normal) = manager.getEnqueued()
    check:
      critical.len == 0
      normal.len == 0
      senderCallCount == 14
      sentMessages.len == 14
      sentMessages[0].msgId == "1"
      sentMessages[1].msgId == "2"
      sentMessages[2].msgId == "3"
      sentMessages[3].msgId == "4"
      sentMessages[4].msgId == "5"
      sentMessages[5].msgId == "6"
      sentMessages[6].msgId == "7"
      sentMessages[7].msgId == "11"
      sentMessages[8].msgId == "13"
      sentMessages[9].msgId == "14"
      sentMessages[10].msgId == "15"
      sentMessages[11].msgId == "8"
      sentMessages[12].msgId == "9"
      sentMessages[13].msgId == "10"

    # Give it time to stop
    manager.stop()
    await sleepAsync(chronos.milliseconds(250))
    ## Then - should be stopped
    check:
      "running: false" in $manager
      startFut.finished()
