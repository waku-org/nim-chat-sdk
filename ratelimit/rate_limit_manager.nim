import std/[times, deques, options]
import ./token_bucket
# import waku/common/rate_limit/token_bucket
import ./store/store
import chronos

type
  CapacityState {.pure.} = enum
    Normal
    AlmostNone
    None

  SendResult* {.pure.} = enum
    PassedToSender
    Enqueued
    Dropped
    DroppedBatchTooLarge

  Priority* {.pure.} = enum
    Critical
    Normal
    Optional

  Serializable* =
    concept x
        x.toBytes() is seq[byte]

  MsgIdMsg[T: Serializable] = tuple[msgId: string, msg: T]

  MessageSender*[T: Serializable] = proc(msgs: seq[MsgIdMsg[T]]) {.async.}

  RateLimitManager*[T: Serializable, S: RateLimitStore] = ref object
    store: S
    bucket: TokenBucket
    sender: MessageSender[T]
    queueCritical: Deque[seq[MsgIdMsg[T]]]
    queueNormal: Deque[seq[MsgIdMsg[T]]]
    sleepDuration: chronos.Duration
    pxQueueHandleLoop: Future[void]

proc new*[T: Serializable, S: RateLimitStore](
    M: type[RateLimitManager[T, S]],
    store: S,
    sender: MessageSender[T],
    capacity: int = 100,
    duration: chronos.Duration = chronos.minutes(10),
    sleepDuration: chronos.Duration = chronos.milliseconds(1000),
): Future[RateLimitManager[T, S]] {.async.} =
  var current = await store.loadBucketState()
  if current.isNone():
    # initialize bucket state with full capacity
    current = some(
      BucketState(budget: capacity, budgetCap: capacity, lastTimeFull: Moment.now())
    )
    discard await store.saveBucketState(current.get())

  return RateLimitManager[T, S](
    store: store,
    bucket: TokenBucket.new(
      current.get().budgetCap,
      duration,
      ReplenishMode.Strict,
      current.get().budget,
      current.get().lastTimeFull,
    ),
): Future[RateLimitManager[T, S]] {.async.} =
  var current = await store.loadBucketState()
  if current.isNone():
    # initialize bucket state with full capacity
    current = some(
      BucketState(budget: capacity, budgetCap: capacity, lastTimeFull: Moment.now())
    )
    discard await store.saveBucketState(current.get())

  return RateLimitManager[T, S](
    store: store,
    bucket: TokenBucket.new(
      current.get().budgetCap,
      duration,
      ReplenishMode.Strict,
      current.get().budget,
      current.get().lastTimeFull,
    ),
    sender: sender,
    queueCritical: Deque[seq[MsgIdMsg[T]]](),
    queueNormal: Deque[seq[MsgIdMsg[T]]](),
    sleepDuration: sleepDuration,
  )

proc getCapacityState[T: Serializable, S: RateLimitStore](
    manager: RateLimitManager[T, S], now: Moment, count: int = 1
): CapacityState =
  let (budget, budgetCap, _) = manager.bucket.getAvailableCapacity(now)
  let countAfter = budget - count
  let ratio = countAfter.float / budgetCap.float
  if ratio < 0.0:
    return CapacityState.None
  elif ratio < 0.3:
    return CapacityState.AlmostNone
  else:
    return CapacityState.Normal

proc passToSender[T: Serializable, S: RateLimitStore](
    manager: RateLimitManager[T, S],
    msgs: seq[tuple[msgId: string, msg: T]],
    now: Moment,
    priority: Priority,
): Future[SendResult] {.async.} =
  let count = msgs.len
  let consumed = manager.bucket.tryConsume(count, now)
  if not consumed:
    case priority
    of Priority.Critical:
      manager.queueCritical.addLast(msgs)
      return SendResult.Enqueued
    of Priority.Normal:
      manager.queueNormal.addLast(msgs)
      return SendResult.Enqueued
    of Priority.Optional:
      return SendResult.Dropped

  let (budget, budgetCap, lastTimeFull) = manager.bucket.getAvailableCapacity(now)
  discard await manager.store.saveBucketState(
    BucketState(budget: budget, budgetCap: budgetCap, lastTimeFull: lastTimeFull)
  )
  await manager.sender(msgs)
  return SendResult.PassedToSender

proc processCriticalQueue[T: Serializable, S: RateLimitStore](
    manager: RateLimitManager[T, S], now: Moment
): Future[void] {.async.} =
  while manager.queueCritical.len > 0:
    let msgs = manager.queueCritical.popFirst()
    let capacityState = manager.getCapacityState(now, msgs.len)
    if capacityState == CapacityState.Normal:
      discard await manager.passToSender(msgs, now, Priority.Critical)
    elif capacityState == CapacityState.AlmostNone:
      discard await manager.passToSender(msgs, now, Priority.Critical)
    else:
      # add back to critical queue
      manager.queueCritical.addFirst(msgs)
      break

proc processNormalQueue[T: Serializable, S: RateLimitStore](
    manager: RateLimitManager[T, S], now: Moment
): Future[void] {.async.} =
  while manager.queueNormal.len > 0:
    let msgs = manager.queueNormal.popFirst()
    let capacityState = manager.getCapacityState(now, msgs.len)
    if capacityState == CapacityState.Normal:
      discard await manager.passToSender(msgs, now, Priority.Normal)
    else:
      # add back to critical queue
      manager.queueNormal.addFirst(msgs)
      break

proc sendOrEnqueue*[T: Serializable, S: RateLimitStore](
    manager: RateLimitManager[T, S],
    msgs: seq[tuple[msgId: string, msg: T]],
    priority: Priority,
    now: Moment = Moment.now(),
): Future[SendResult] {.async.} =
  let (_, budgetCap, _) = manager.bucket.getAvailableCapacity(now)
  if msgs.len.float / budgetCap.float >= 0.3:
    # drop batch if it's too large to avoid starvation
    return SendResult.DroppedBatchTooLarge

  let capacityState = manager.getCapacityState(now, msgs.len)
  case capacityState
  of CapacityState.Normal:
    return await manager.passToSender(msgs, now, priority)
  of CapacityState.AlmostNone:
    case priority
    of Priority.Critical:
      return await manager.passToSender(msgs, now, priority)
    of Priority.Normal:
      manager.queueNormal.addLast(msgs)
      return SendResult.Enqueued
    of Priority.Optional:
      return SendResult.Dropped
  of CapacityState.None:
    case priority
    of Priority.Critical:
      manager.queueCritical.addLast(msgs)
      return SendResult.Enqueued
    of Priority.Normal:
      manager.queueNormal.addLast(msgs)
      return SendResult.Enqueued
    of Priority.Optional:
      return SendResult.Dropped

proc getEnqueued*[T: Serializable, S: RateLimitStore](
    manager: RateLimitManager[T, S]
): tuple[
  critical: seq[tuple[msgId: string, msg: T]], normal: seq[tuple[msgId: string, msg: T]]
] =
  var criticalMsgs: seq[tuple[msgId: string, msg: T]]
  var normalMsgs: seq[tuple[msgId: string, msg: T]]

  for batch in manager.queueCritical:
    criticalMsgs.add(batch)

  for batch in manager.queueNormal:
    normalMsgs.add(batch)

  return (criticalMsgs, normalMsgs)

proc queueHandleLoop*[T: Serializable, S: RateLimitStore](
    manager: RateLimitManager[T, S],
    nowProvider: proc(): Moment {.gcsafe.} = proc(): Moment {.gcsafe.} =
      Moment.now(),
) {.async.} =
  while true:
    try:
      let now = nowProvider()
      await manager.processCriticalQueue(now)
      await manager.processNormalQueue(now)
    except Exception as e:
      echo "Error in queue processing: ", e.msg

    # configurable sleep duration for processing queued messages
    await sleepAsync(manager.sleepDuration)

proc start*[T: Serializable, S: RateLimitStore](
    manager: RateLimitManager[T, S],
    nowProvider: proc(): Moment {.gcsafe.} = proc(): Moment {.gcsafe.} =
      Moment.now(),
) {.async.} =
  manager.pxQueueHandleLoop = queueHandleLoop(manager, nowProvider)

proc stop*[T: Serializable, S: RateLimitStore](
    manager: RateLimitManager[T, S]
) {.async.} =
  if not isNil(manager.pxQueueHandleLoop):
    await manager.pxQueueHandleLoop.cancelAndWait()

func `$`*[T: Serializable, S: RateLimitStore](
    b: RateLimitManager[T, S]
): string {.inline.} =
  if isNil(b):
    return "nil"
  return
    "RateLimitManager(critical: " & $b.queueCritical.len & ", normal: " &
    $b.queueNormal.len & ")"
