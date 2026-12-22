# pocketmatter

https://github.com/user-attachments/assets/9f3d1d2d-f88c-4ad1-b853-21eab34da8d1

Some physics in your pocket. 

I was curious what might be possible with vibe-FPGA. Codex and Claude really rose to the task.

Extract the [release ZIP](https://github.com/medium-fi/pocketmatter/releases/latest) to the microSD root.<br>
**openFPGA → Others → pocketmatter**

## Controls

**D-pad** slosh · **L + D-pad** orbit · **R + D-pad** carry the marble<br>
**A** use tool · **Select** next scene · **Start** pause · **Y** watch

<details>
<summary>Inside the FPGA</summary>

Physics, rendering and audio run in parallel. The dotted arrows show how the
[frame controller](rtl/matter.sv) keeps them in sync. The solver waits for projection
before changing particle positions. A page flip triggers the matching sound.

```text
     .------------------- SHARED PARTICLE STATE -------------------.
     |                dual-port RAM   8192 x 75 bits               |
 .-->|     port A   solver                    port B   renderer    |
 |   '-----------+------------------------------------+------------'
 |               |                                    |
 |        NEIGHBOR SEARCH                     SCREEN PROJECTION
 |    8192 linked cell heads               orthographic transform
 |  even/odd fixed-point lanes             quarter-pixel centers
 |               |                                    |
 |      DENSITY & PRESSURE                            |
 |    w(r) = round(128*(1-r/2)^2)                     |
 |    rho  = sum(w) + wall term                       |
 |    p    = clamp((rho-224)>>2, 0, 63)               |
 |               |                                    |
 |            barrier <..... projection complete .....+
 |               |                                    |
 |               |                          .---------+---------.
 |               |                          |                   |
 |          FORCE SOLVE              SURFACE REBUILD       LIGHT MAPS
 |      pair forces + drag            depth splats        3 x 3 splats
 |      semi-implicit Euler          448 x 8 strips         caustics
 |     wall + sphere contact         7/11 px normals       reflections
 |               |                          |                   |
 '--- writeback -+                          '---------+---------'
                 |                                    |
          SOUND TRIGGERS                      MATERIAL SHADING
         7 motion counters                   Snell + Fresnel LUT
          + marble impact                     3 x RGB565 pages
                 |                                    |
           audio latch <........ page flip ........ vblank
                 |                                    |
          SOUND SYNTHESIS                       VIDEO SCANOUT
       32 time-shared voices                   separable bloom
           48 kHz stereo                     448 x 392 at 60 Hz
```

| Stage | Algorithm |
| --- | --- |
| [Controls](rtl/playback.sv) | Camera yaw sets the [D-pad force](rtl/matter.sv#L87) in steps of 1/16 turn. |
| [Solver](rtl/fluid.sv) | Each lane visits neighbors within two spacings (`r < 2`) for density, then forces. |
| [Materials](rtl/fluid.sv#L475) | Water pressure `p` rises with density `rho`. Sand sets `p = 0` and uses stiffer contacts. |
| [Whirlpool](rtl/fluid.sv#L514) | A radial spring confines the current. The jet pushes water upward under the marble. |
| [Buoyancy](rtl/fluid.sv#L725) | Water near the sphere supplies lift, drag and the reaction to contact. |
| [Rasterizer](rtl/raster.sv) | Paraboloid splats give the nearest depth and accumulate water thickness. |
| [Surface](rtl/surface.sv) | The normal filter widens from 7 to 11 pixels over thick water, preserving fine spray. |
| [Light maps](rtl/field.sv) | An octahedral map captures the marble’s view. Water slopes steer light onto the floor. |
| [Shading](rtl/light.sv) | [Lookup tables](fpga/tables.py) give refraction offsets and Fresnel weights. Thick water softens foam from shear. |
| [Display](rtl/store.sv) | Three pages rotate in [SDRAM](rtl/mobile.sv). Scanout adds [bloom](rtl/optics.sv) and [diagnostics](rtl/monitor.sv). |
| [Sound](rtl/sound.sv) | Motion and impacts drive filtered noise, pitch sweeps and a tank resonance near 480 Hz. |

</details>

[All controls](pocket/Cores/medium-fi.PocketMatter/info.txt) · [Build](Makefile) · [MIT](LICENSE) · [Framework terms](https://github.com/open-fpga/core-template/blob/da3a021b1eaf742604d86d8dc9b33a6666263e6a/src/fpga/apf/apf_top.v#L1-L15)
