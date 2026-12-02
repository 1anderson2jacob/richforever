// Items a vendor sells in unlimited supply (mostly crafting reagents). The API reports a buy
// price for nearly every item whether or not any vendor sells it, so the data file only
// publishes `vendorBuy` for items listed here. Extend as recipes are added; verify in game.
export const VENDOR_ITEMS: ReadonlySet<number> = new Set([
  159, // Refreshing Spring Water
  2320, // Coarse Thread
  2321, // Fine Thread
  2324, // Bleach
  2325, // Black Dye
  2604, // Red Dye
  2605, // Green Dye
  2678, // Mild Spices
  2692, // Hot Spices
  2880, // Weak Flux
  3371, // Empty Vial
  3372, // Leaded Vial
  3466, // Strong Flux
  3713, // Soothing Spices
  3857, // Coal
  4289, // Salt
  4291, // Silken Thread
  4340, // Gray Dye
  4341, // Yellow Dye
  4342, // Purple Dye
  4399, // Wooden Stock
  4400, // Heavy Stock
  4470, // Simple Wood
  6217, // Copper Rod
  6260, // Blue Dye
  6261, // Orange Dye
  8343, // Heavy Silken Thread
  8925, // Crystal Vial
  10290, // Pink Dye
  11291, // Star Wood
  14341, // Rune Thread
  18256, // Imbued Vial
]);
