All images are 1024x1024 and tile seamlessly. Drop each one into the matching slot on the ground_chunks node
(Inspector > "Ground textures", plus "Grass" for grass):

  grass.png         -> Grass > Grass Texture
  dirt.png          -> Tex Dirt
  grass_dry.png     -> Tex Dry Grass
  stone.png         -> Tex Stone
  rock_brown.png    -> Tex Rock Brown
  rock_black.png    -> Tex Rock Black        (volcano slopes, ash, cooled lava)
  riverbed.png      -> Tex River Bed
  lakebed.png       -> Tex Lake Bed
  oceanbed.png      -> Tex Ocean Bed
  river_shore.png   -> Tex River Shore
  lake_shore.png    -> Tex Lake Shore
  beach.png         -> Tex Beach             (ocean shores)
  sand.png, snow.png -> spare (for the sand/snow slots you add yourself)

optional_normal_maps/ holds a bump map for each image. grass_n.png goes in Grass > Grass Normal Texture; the rest are
for your own materials.
