import std/[times, deques]
import chronos

type
  BucketState* = object
    budget*: int
    budgetCap*: int
    lastTimeFull*: Moment

  RateLimitStoreConcept* =
    concept s
        s.saveBucketState(BucketState) is Future[bool]
        s.loadBucketState() is Future[BucketState]
