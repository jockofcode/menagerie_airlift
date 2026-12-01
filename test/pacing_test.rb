# Frame pacing and preemptible painting (lib/airlift/pacing.rb): the
# refresh period measured from frame intervals and the paint budget sized
# from it, and painting a canvas inside a Fiber that yields whenever its
# deadline passes -- in short slices, and to exactly the same pixels as
# painting it in one go. Run with:
#   spinel test/pacing_test.rb -o build/pacing_test && ./build/pacing_test
require_relative "../lib/airlift/config"
require_relative "../lib/airlift/canvas"

$failures = 0

def check(ok, what)
  if ok
    puts "  ok   #{what}"
  else
    puts "  FAIL #{what}"
    $failures += 1
  end
end

def near(a, b, tol)
  (a - b).abs <= tol
end

# ---- FramePacer ----

puts "FramePacer"
p165 = FramePacer.new
check(!p165.ready?, "not ready before any frames")
check(p165.paint_budget_ms == 0.0, "no paint budget before it has measured")
i = 0
while i < FramePacer::WARMUP_FRAMES + FramePacer::SAMPLE_FRAMES - 1
  p165.observe(1000.0 / 165.0)
  i += 1
end
check(!p165.ready?, "still measuring one frame short of its samples")
p165.observe(1000.0 / 165.0)
check(p165.ready?, "ready once warmed up and sampled")
check(near(p165.period_ms, 6.06, 0.01), "165 Hz period is 6.06 ms (got #{p165.period_ms.round(3)})")
check(near(p165.paint_budget_ms, 3.03, 0.01), "165 Hz budget is half a frame (got #{p165.paint_budget_ms.round(3)})")

p60 = FramePacer.new
i = 0
while i < 40
  p60.observe(i % 2 == 0 ? 16.0 : 17.0)
  i += 1
end
check(near(p60.period_ms, 16.5, 0.6), "60 Hz period from jittery 16/17 ms frames (got #{p60.period_ms})")
check(p60.paint_budget_ms == FramePacer::BUDGET_MAX_MS, "60 Hz budget capped at #{FramePacer::BUDGET_MAX_MS} ms")

# Stalls while measuring (and wild warmup frames) don't skew the median.
ps = FramePacer.new
i = 0
while i < 40
  v = 1000.0 / 120.0
  v = 500.0 if i < FramePacer::WARMUP_FRAMES
  v = 250.0 if i == 20 || i == 25 || i == 31
  ps.observe(v)
  i += 1
end
check(near(ps.period_ms, 8.33, 0.01), "stalls ignored: 120 Hz still 8.33 ms (got #{ps.period_ms.round(3)})")

# Uncapped (no vsync) frames of well under a millisecond: the floor.
pu = FramePacer.new
i = 0
while i < 40
  pu.observe(0.3)
  i += 1
end
check(pu.paint_budget_ms == FramePacer::BUDGET_MIN_MS, "budget never below #{FramePacer::BUDGET_MIN_MS} ms")

# Further frames after it is ready don't change the measurement.
p165.observe(100.0)
check(near(p165.period_ms, 6.06, 0.01), "measurement fixed once taken")

# ---- Preemptible painting ----

# A scene with every kind of per-pixel work the art uses: fills, SDF
# shapes, glows, shadows, noise grain.
def paint_scene(c)
  c.fill(0.1, 0.2, 0.4, 1.0)
  c.vgradient(0, 0, 480, 160, 0.2, 0.4, 0.9, 0.7, 0.8, 1.0, 1.0)
  k = 0
  while k < 24
    c.disc(20.0 + k * 19.0, 140.0 + (k % 5) * 18.0, 14.0 + (k % 3) * 6.0, 0.9, 0.5 - k * 0.01, 0.2, 0.9)
    c.capsule(10.0 + k * 20.0, 300.0, 30.0 + k * 18.0, 200.0, 5.0, 0.3, 0.7, 0.3, 1.0)
    k += 1
  end
  c.glow_blend(240.0, 120.0, 110.0, 1.5, 1.0, 0.9, 0.6, 0.8)
  c.shadow_ellipse(240.0, 300.0, 140.0, 20.0, 12.0, 0.5, 0.8)
  c.grain(0, 0, 480, 320, 0.05, 7, 0.25)
  c
end

def same_pixels(a, b)
  y = 0
  while y < a.h
    x = 0
    while x < a.w
      pa = a.pixel(x, y)
      pb = b.pixel(x, y)
      return false if pa[0] != pb[0] || pa[1] != pb[1] || pa[2] != pb[2] || pa[3] != pb[3]
      x += 1
    end
    y += 1
  end
  true
end

puts "Preemptible painting"
t = clock_ms
ref = paint_scene(Canvas.new(480, 320))
whole_ms = clock_ms - t
check(PAINT_YIELD.yields == 0, "no deadline: painting never yields (#{whole_ms.round(1)} ms in one go)")

budget = 1.0
sliced = Canvas.new(480, 320)
f = Fiber.new do
  paint_scene(sliced)
  true
end
slices = []
done = false
while !done
  t0 = clock_ms
  PAINT_YIELD.deadline = t0 + budget
  done = f.resume
  PAINT_YIELD.deadline = 0.0
  slices.push(clock_ms - t0)
end
sorted = slices.sort
check(slices.length > 3, "a #{whole_ms.round(1)} ms paint ran in #{slices.length} slices")
check(sorted[sorted.length / 2] <= budget + 0.5, "median slice #{sorted[sorted.length / 2].round(2)} ms within the #{budget} ms budget")
check(sorted[(sorted.length * 9) / 10] <= budget + 1.5, "90th percentile slice #{sorted[(sorted.length * 9) / 10].round(2)} ms near the budget")
check(same_pixels(ref, sliced), "sliced painting gives exactly the same pixels")
check(PAINT_YIELD.deadline == 0.0, "deadline cleared after painting")

puts $failures == 0 ? "OK" : "#{$failures} FAILURES"
exit($failures == 0 ? 0 : 1)
