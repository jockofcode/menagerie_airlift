# Render interpolation (Game#begin_render / #end_render): positions drawn
# between the last two sim steps by how far the clock has got into the
# next one, jumps drawn where they land, and the simulation itself never
# touched -- a game drawn every frame plays out exactly like one that is
# never drawn. Run with:
#   spinel test/interp_test.rb -o build/interp_test && ./build/interp_test
require_relative "../lib/airlift/config"
require_relative "../lib/airlift/game"

$failures = 0

def check(ok, what)
  if ok
    puts "  ok   #{what}"
  else
    puts "  FAIL #{what}"
    $failures += 1
  end
end

def near(a, b)
  (a - b).abs < 1.0e-9
end

def fresh_game
  g = Game.new
  g.reseed(7)
  g.new_game
  g.ai = true
  g.lives = 40
  g
end

# Every position the view reads, in one list, to compare two games exactly.
def positions(g)
  out = [g.chopper.x, g.chopper.y, g.cam_x, g.score.to_f, g.saved.to_f, g.lost.to_f, g.time_ms]
  [g.goats, g.drifts, g.yetis, g.eagles, g.ravens, g.bullets, g.bombs, g.snowballs,
   g.particles, g.popups, g.crates, g.bears, g.devils, g.herds, g.flares].each do |list|
    out.push(list.length.to_f)
    list.each do |e|
      out.push(e[:x])
      out.push(e[:y]) if e[:y] != nil
    end
  end
  out
end

# ---- Blending between steps ----

puts "Blending"
g = fresh_game
# Past the intro and off the pad: the AI flying the mission.
n = 0
while n < 3000 && (g.screen != :play || g.chopper.landed || n < 400)
  g.update(STEP_MS)
  n += 1
end
g.update(STEP_MS)
x1 = g.chopper.x
y1 = g.chopper.y
cam1 = g.cam_x
g.update(STEP_MS)
x2 = g.chopper.x
y2 = g.chopper.y
cam2 = g.cam_x
check(x1 != x2 || y1 != y2, "the chopper moved in the last step (#{x1.round(2)},#{y1.round(2)} -> #{x2.round(2)},#{y2.round(2)})")

check(near(g.render_alpha, 0.0), "right on a step, alpha is 0")
g.begin_render
check(near(g.chopper.x, x1) && near(g.chopper.y, y1), "alpha 0 draws the chopper where the last step began")
check(near(g.cam_x, cam1), "alpha 0 draws the camera where the last step began")
g.end_render
check(g.chopper.x == x2 && g.chopper.y == y2 && g.cam_x == cam2, "end_render puts the true positions back exactly")

g.update(STEP_MS * 0.25)
check(near(g.render_alpha, 0.25), "a quarter step on, alpha is 0.25 (got #{g.render_alpha})")
check(g.chopper.x == x2, "no sim step ran for a quarter step")
g.begin_render
check(near(g.chopper.x, x1 + (x2 - x1) * 0.25) && near(g.chopper.y, y1 + (y2 - y1) * 0.25),
      "the chopper is drawn a quarter of the way along its last step")
check(near(g.cam_x, cam1 + (cam2 - cam1) * 0.25), "so is the camera")
g.end_render
check(g.chopper.x == x2 && g.chopper.y == y2, "and restored")

# Entities blend the same way; ones born this step are drawn where they are.
g.update(STEP_MS * 0.75)        # finishes the step: alpha back to 0
g.particles.push({ x: 1000.0, y: 200.0, vx: 3.0, vy: -2.0, life: 5000.0, max: 5000.0, size: 3.0, r: 1.0, g: 1.0, b: 1.0, kind: 0 })
spark = g.particles[g.particles.length - 1]
g.update(STEP_MS)               # one step: it has a previous position and moves
g.update(STEP_MS * 0.5)
px = spark[:px]
py = spark[:py]
tx = spark[:x]
ty = spark[:y]
check(px != nil && (tx != px || ty != py), "a launched particle moved in its step (#{px} -> #{tx})")
g.begin_render
check(near(spark[:x], px + (tx - px) * 0.5) && near(spark[:y], py + (ty - py) * 0.5), "a particle is drawn halfway along its step")
g.end_render
check(spark[:x] == tx && spark[:y] == ty, "and restored")
g.particles.push({ x: 4321.0, y: 99.0, vx: 0.0, vy: 0.0, life: 100.0, max: 100.0, size: 3.0, r: 1.0, g: 1.0, b: 1.0, kind: 0 })
g.begin_render
newest = g.particles[g.particles.length - 1]
check(newest[:x] == 4321.0 && newest[:y] == 99.0, "an entity with no previous step is drawn where it is")
g.end_render

# A jump further than Game::SNAP_DIST in one step is drawn where it lands.
g.update(STEP_MS * 0.5)         # a step boundary
g.update(STEP_MS * 0.5)
landed_x = g.chopper.x + Game::SNAP_DIST * 3.0
g.chopper.x = landed_x
g.begin_render
check(g.chopper.x == landed_x, "a teleport is drawn where it lands, not swept across")
g.end_render
check(g.chopper.x == landed_x, "and restored")

# ---- The simulation is untouched ----

puts "Determinism"
a = fresh_game
b = fresh_game
frames = 0
mismatch = -1
rendered = 0
dts = [6.06, 6.06, 5.9, 6.3, 6.06, 12.1, 6.06, 33.0, 6.06, 16.7, 6.06, 7.2, 4.8]
while frames < 30000 && a.screen != :game_over && a.screen != :entry
  dt = dts[frames % dts.length]
  a.update(dt)
  b.update(dt)
  b.begin_render
  rendered += 1 if b.chopper.x != a.chopper.x || b.cam_x != a.cam_x
  b.end_render
  if frames % 500 == 0 && mismatch < 0
    pa = positions(a)
    pb = positions(b)
    same = pa.length == pb.length
    i = 0
    while same && i < pa.length
      same = false if pa[i] != pb[i]
      i += 1
    end
    mismatch = frames unless same
  end
  frames += 1
end
secs = (a.time_ms / 1000.0).round
check(mismatch < 0, "drawn and undrawn games identical over #{frames} frames, #{secs}s simulated, mission #{a.mission}, score #{a.score}#{mismatch >= 0 ? " (first differ at frame #{mismatch})" : ""}")
check(rendered > frames / 4, "and the drawn one really was drawn between steps (#{rendered} of #{frames} frames)")
pa = positions(a)
pb = positions(b)
same = pa.length == pb.length
i = 0
while same && i < pa.length
  same = false if pa[i] != pb[i]
  i += 1
end
check(same, "identical at the end too (#{pa.length} values)")

puts $failures == 0 ? "OK" : "#{$failures} FAILURES"
exit($failures == 0 ? 0 : 1)
