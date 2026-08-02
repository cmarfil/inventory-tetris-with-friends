===============================================================================
 INVENTORY TETRIS MP FIX - HOW TO CHANGE THE INVENTORY SIZE AND ITEM WEIGHT
===============================================================================

 For additional support, join the Discord:  https://discord.gg/kWqp33FsA8

-------------------------------------------------------------------------------
 EVERY SETTING, AT A GLANCE
-------------------------------------------------------------------------------

  ITEM WEIGHT  -  one setting, on the "Inventory Tetris" sandbox page:

      Item Weight Multiplier            default 0.10

  INVENTORY SIZE  -  five settings, on the "Inventory Tetris: Inventory Space"
  page. Each is added to BOTH the width and the height of a grid:

      Clothing Pocket Size Bonus        default 1   <-- THE PANTS ONE
      Bag & Backpack Size Bonus         default 1
      World Container Size Bonus        default 3
      Organized Trait: Bonus Grid Size  default 1
      Disorganized Trait: Penalty       default 1

  All six also live in one file, if you would rather edit a file than use the
  sandbox menus:  media/lua/shared/InventoryTetris/TetrisMPConfig.lua

-------------------------------------------------------------------------------
 ITEM WEIGHT
-------------------------------------------------------------------------------

Item Weight Multiplier is the ONLY weight setting. Every item in the game is
multiplied by it - a nail, a fridge, a car door, items added by other mods, the
lot. There is nothing else to line up.

    0.10   (default) everything weighs a tenth of normal. Your grid fills up
           long before you get encumbered, but heavy things are still heavier
           than light ones.
    0.01   near weightless. Grid space is the only thing that limits you.
    1.00   off. Vanilla weights, encumbrance matters again.

It does NOT change how many slots anything takes. Item footprints and stack
sizes are always worked out from the item's ORIGINAL weight, so you can turn
this dial to anything you like and every item stays exactly the size it is.

  If you used the older version: "Minimum Item Weight" and "Maximum Item Weight"
  are gone. They are what made the feature look random - a maximum of 0.01
  flattened every item in the game to the same weight, and three numbers all had
  to agree before anything sensible happened. Old values left in a server's
  SandboxVars file are simply ignored; you do not need to remove them.

-------------------------------------------------------------------------------
 INVENTORY SIZE
-------------------------------------------------------------------------------

"My pants have 20+ slots, that's silly, how do I reduce it?"

You do NOT need to edit any files. Everything is a sandbox option now.
Look for the sandbox page:

        Inventory Tetris: Inventory Space

There are five settings on it. Each one is added to BOTH the width and the
height of a grid, so +1 is a bigger change than it sounds:

  Clothing Pocket Size Bonus        default 1   <-- THE PANTS ONE
  Bag & Backpack Size Bonus         default 1
  World Container Size Bonus        default 3   (crates, shelves, trunks...)
  Organized Trait: Bonus Grid Size  default 1
  Disorganized Trait: Penalty       default 1

Set a value to 0 and that category goes back to the unmodified Inventory
Tetris size. Negative values shrink it below that (nothing ever goes below
1x1).

-------------------------------------------------------------------------------
 WHY +1 IS SUCH A BIG DEAL
-------------------------------------------------------------------------------

Clothing pockets are defined as several tiny grids, usually 1x1. Adding 1 to
each side turns a 1x1 pocket into 2x2. Trousers have four pockets:

  Clothing Pocket Bonus 0  ->  4 x (1x1) =  4 slots   (base mod)
  Clothing Pocket Bonus 1  ->  4 x (2x2) = 16 slots   (this mod's default)
  Clothing Pocket Bonus 2  ->  4 x (3x3) = 36 slots

The Organized trait stacks on top of that, which is how you get past 20:

  Pocket Bonus 1 + Organized 1  ->  4 x (3x3) = 36 slots

So if you want realistic trousers:
  Clothing Pocket Size Bonus = 0   and, if you like,
  Organized Trait Bonus      = 0

Big backpacks are much less sensitive, because their grid is already large -
a 6x4 bag goes 24 -> 35 -> 48 over the same three steps.

The base mod's old "Bonus Grid Size" option still exists on the main
Inventory Tetris page. It is added on top of all five settings above and
applies to everything. Leave it at 0 unless you want a blanket increase.

-------------------------------------------------------------------------------
 WHERE TO SET IT
-------------------------------------------------------------------------------

First, the one rule that catches everybody:

  *** A SAVE THAT ALREADY EXISTS KEEPS THE SANDBOX SETTINGS IT WAS MADE WITH.
      That is true in single player AND on servers. ***

  Once a world exists, its sandbox values live in map_sand.bin inside the save
  folder, and that copy is what gets used. Editing the settings somewhere else
  does not automatically override it. See "CHANGING AN EXISTING WORLD" below.

  On a brand new world, all of the routes below just work.

SINGLE PLAYER
  Solo -> pick a mode -> "Custom Sandbox" (or the Sandbox Options button) ->
  scroll to "Inventory Tetris: Inventory Space".

MULTIPLAYER - NON-DEDICATED HOST (hosting from your own game)
  Main menu: Host -> Manage Settings.
  Or in-game: ESC -> Hosts -> Edit Config.
  The mod's options appear there like any other sandbox option. This writes to
  Zomboid\Server\<servername>_SandboxVars.lua, the same file a dedicated server
  uses.

MULTIPLAYER - DEDICATED SERVER (including rented hosts: Nitrado, GPortal, GTX...)
  Yes, this works on rented servers. What you need is file access, not the
  host's web settings page.

  Both Workshop items must be installed and listed in the server configuration:

      Mods=EQUIPMENT_UI;INVENTORY_TETRIS_WITH_FRIENDS
      WorkshopItems=2950902979;3769773293

  Equipment UI is a required dependency, including on a dedicated server. If
  either ID is missing, the server skips Inventory Tetris before any of its Lua
  can run. A local test copy must also keep id=INVENTORY_TETRIS_WITH_FRIENDS in mod.info;
  changing the ID means the Mods= entry no longer refers to it.

  Rented control panels build their pretty "Sandbox Settings" web page from a
  list of VANILLA options, so mod options usually do not appear in it. Use the
  panel's File Manager or FTP/SFTP instead. On Nitrado the path is
  zomboid > profile > zomboid > Server (SFTP is on port 8822, plain FTP 8821,
  credentials under Service Settings).

  The file is  <servername>_SandboxVars.lua  - servertest_SandboxVars.lua
  unless you renamed the server.

  *** STOP THE SERVER BEFORE YOU EDIT IT. *** Project Zomboid rewrites this
  file when it shuts down, so anything you change while it is running gets
  overwritten.

  The mod's settings go in a nested table named InventoryTetris. They do NOT
  go at the top level of the file - put them at the root and the mod will not
  see them. Add this block inside the existing SandboxVars = { ... }:

      SandboxVars = {
          ...whatever is already in here, leave it alone...

          InventoryTetris = {
              PocketGridBonus = 1,
              BagGridBonus = 1,
              WorldGridBonus = 3,
              OrganizedGridBonus = 1,
              DisorganizedGridPenalty = 1,
              ItemWeightMultiplier = 0.10,
          },
      }

  Mind the commas - a missing one makes the whole file fail to load. If an
  InventoryTetris = { ... } block already exists, edit the values in it rather
  than adding a second one.

  EASIER ROUTE, no Lua by hand: start a local game with the mod enabled, go to
  Host -> Manage Settings, set the options the way you want, save. That writes
  a correct Zomboid\Server\<servername>_SandboxVars.lua on your PC. Upload that
  file to your host, or just copy the InventoryTetris block out of it.

  If the server already has a world, editing this file is usually NOT enough on
  its own. See the next section.

  Once the server has the settings, it sends them to every client
  automatically. Players do NOT need to change anything on their end, and they
  should not try to - see the warning below.

-------------------------------------------------------------------------------
 CHANGING AN EXISTING WORLD
-------------------------------------------------------------------------------

The good news for this mod specifically: grid sizes are worked out fresh every
session, so the moment a new value actually loads it applies everywhere. There
is no need for new chunks or a new map, unlike loot rarity or zombie
population. The only problem is getting the new value to load at all, because
the save's own copy takes priority.

Pick whichever of these suits you.

  1. EDIT THE MOD'S CONFIG FILE  (easiest, single player only)
     Set USE_SANDBOX_OPTIONS = false in TetrisMPConfig.lua and edit the numbers
     there. This bypasses sandbox entirely, so the save cannot override it.
     Details in the next section. Do NOT do this on a server - every player
     would need the identical file.

  2. DELETE map_sand.bin  (works for solo and servers)
     Back up the save first. Delete map_sand.bin from the save folder and the
     game rebuilds it from the sandbox settings on next load.
       Solo:   Zomboid\Saves\<mode>\<save name>\map_sand.bin
       Server: the server's save folder, e.g.
               Zomboid\Saves\Multiplayer\<servername>\map_sand.bin
     Some hosts put the save under a .cache folder - look for map_sand.bin.

  3. SWAP IN A map_sand.bin YOU BUILT YOURSELF  (most reliable for servers)
     Start a new local game with the settings you want, let it generate, then
     copy that save's map_sand.bin over the server's. This is the method
     server admins tend to trust most.

For 2 and 3 the server must be stopped, and take a backup before touching
anything inside a save folder.

-------------------------------------------------------------------------------
 EDITING THE CONFIG FILE (advanced / single player)
-------------------------------------------------------------------------------

The config file is:

  media/lua/shared/InventoryTetris/TetrisMPConfig.lua

...inside the mod's "42" folder. It is commented and holds all six settings -
the five grid bonuses and the item weight multiplier. There is nothing to
configure anywhere else.

By default the sandbox options win, so editing the numbers there
only changes what a brand new save starts with. To make the file the boss
instead, set:

  TetrisMPConfig.USE_SANDBOX_OPTIONS = false

That makes the file's numbers apply immediately, including on an existing
save - which is the easy way to fix a save you have already started.

WARNING - MULTIPLAYER: do not do this on a server. Grid layouts have to be
identical for every player, or the same container will look different to
different people and items will get pushed into the overflow list. On a
server, use the sandbox options so the server decides for everyone.

WARNING - the file is overwritten whenever the mod updates on Steam. Sandbox
options survive updates; file edits do not.

-------------------------------------------------------------------------------
 CHANGING SETTINGS ON AN EXISTING SAVE
-------------------------------------------------------------------------------

Making grids BIGGER is always safe.

Making grids SMALLER does not destroy anything, but items that no longer fit
get moved into the container's overflow area - the plain list underneath the
grid. Nothing is lost; drag them somewhere else, or drop them. Expect to do
some tidying the first time you open your old backpacks. Bag icons may also
change size, since a bag's footprint is based on how much it holds.

Changing Item Weight Multiplier on an existing save is safe and instant. It
does not touch item footprints, so nothing gets rearranged and nothing goes to
overflow.

-------------------------------------------------------------------------------
 OTHER SETTINGS WORTH KNOWING
-------------------------------------------------------------------------------

On the main "Inventory Tetris" sandbox page:

  Enforce Vanilla Container Capacity (default off)
      Turn on to keep vanilla's weight limit per container on top of the grid.

  Bonus Grid Size (default 0)
      The base mod's blanket bonus. Added on top of all five size settings.

===============================================================================
