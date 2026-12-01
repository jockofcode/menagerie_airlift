# Frame pacing: a sub-millisecond clock, the display's refresh period as
# measured from the frame loop, and the cooperative yield that lets the
# background painting (Art#paint_some) stop mid-shape when its slice of a
# frame is used up.

# Milliseconds from a monotonic clock, with sub-millisecond resolution
# (SDL's tick count is whole milliseconds, too coarse for a 6 ms frame).
def clock_ms
  Process.clock_gettime(Process::CLOCK_MONOTONIC) * 1000.0
end

# Measures the display's refresh period from the frame loop's own intervals
# while nothing else is running (no background painting), and sizes the
# background painting's slice of each frame from it: half a frame, so the
# loop still makes every vsync. 60 Hz gets 8 ms, 165 Hz about 3 ms.
class FramePacer
  # Frames ignored at first (window mapping, first presents), then frames
  # measured. Half a second at most on any display.
  WARMUP_FRAMES = 10
  SAMPLE_FRAMES = 30
  BUDGET_SHARE  = 0.5
  BUDGET_MIN_MS = 1.0
  BUDGET_MAX_MS = 8.0

  attr_reader :period_ms

  def initialize
    @seen = 0
    @samples = [0.0]
    @samples.pop
    @period_ms = 0.0
  end

  # Feed one frame's interval (ms). The median of the samples is the
  # period, so a stall or two while measuring doesn't skew it.
  def observe(interval_ms)
    return if ready?
    @seen += 1
    return if @seen <= WARMUP_FRAMES
    @samples.push(interval_ms)
    if @samples.length >= SAMPLE_FRAMES
      sorted = @samples.sort
      @period_ms = sorted[sorted.length / 2]
    end
  end

  def ready?
    @period_ms > 0.0
  end

  # The background painting's budget per frame; nothing until measured.
  def paint_budget_ms
    return 0.0 unless ready?
    b = @period_ms * BUDGET_SHARE
    b = BUDGET_MIN_MS if b < BUDGET_MIN_MS
    b = BUDGET_MAX_MS if b > BUDGET_MAX_MS
    b
  end
end

# The yield point for painting inside a Fiber. Canvas's per-pixel writes
# and noise samples call tick; every TICK_EVERY calls it reads the clock,
# and once past the deadline it yields the painting fiber, which carries on
# from that very pixel when it is next resumed. With no deadline (0.0,
# startup or ensure_level) it never yields, so painting outside a fiber is
# unaffected.
class PaintYield
  TICK_EVERY = 256

  attr_reader :yields

  def initialize
    @n = 0
    @deadline = 0.0
    @yields = 0
  end

  # Set only around a Fiber#resume of a painting fiber, and cleared after.
  def deadline=(ms)
    @deadline = ms
    @n = 0
  end

  def deadline
    @deadline
  end

  def tick
    @n += 1
    return if @n < TICK_EVERY
    @n = 0
    check
  end

  # Yields now if the deadline has passed (also called between paint steps).
  def check
    return if @deadline <= 0.0
    if clock_ms >= @deadline
      @yields += 1
      Fiber.yield(false)
    end
  end
end

PAINT_YIELD = PaintYield.new
