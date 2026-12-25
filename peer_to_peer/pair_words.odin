package p2p

// The words of a short pairing code (`7-crossover-clockwork`, see pair_code.odin): 256 plain, easy to say nouns, so each word is one
// byte. No word starts another one, and the list was filtered so that no two are one edit apart: a word misheard or mistyped by a
// letter or two is told from the others (`PairCodeSuggest`). Never reorder or change a word: a code made by another version of the
// program would not read back. Our own list (not the PGP word list that magic-wormhole uses): the codes do not meet.

PAIR_WORDS :: [256]string{
    "acorn", "actor", "adder", "alarm", "album", "alley", "amber", "angle",
    "apple", "apron", "arrow", "ashes", "atlas", "attic", "autumn", "badge",
    "bagel", "baker", "balloon", "bamboo", "banjo", "beacon", "bell", "bench",
    "berry", "bicycle", "bison", "blanket", "blossom", "bonus", "bottle", "bronze",
    "brush", "bucket", "bundle", "butter", "cabin", "cactus", "camel", "canyon",
    "carpet", "castle", "cedar", "chimney", "cider", "circle", "clover", "cobweb",
    "coconut", "comet", "compass", "copper", "coral", "cotton", "cradle", "crater",
    "cricket", "crystal", "curtain", "cypress", "daisy", "dancer", "delta", "desert",
    "diamond", "dolphin", "donkey", "dragon", "dune", "eagle", "echo", "engine",
    "falcon", "feather", "fiddle", "finch", "flame", "flute", "forest", "fossil",
    "fountain", "fox", "galaxy", "garden", "garlic", "geyser", "ginger", "glacier",
    "goblet", "granite", "grape", "guitar", "harbor", "harvest", "hazel", "helmet",
    "heron", "hickory", "hill", "honey", "horizon", "island", "ivory", "jaguar",
    "jasmine", "jelly", "jester", "kitten", "lagoon", "lantern", "lava", "lemon",
    "leopard", "lilac", "linen", "lizard", "lobster", "magnet", "mango", "maple",
    "meadow", "melon", "mirror", "monsoon", "mosaic", "muffin", "mustard", "needle",
    "nickel", "nutmeg", "oasis", "ocean", "olive", "onion", "orchid", "otter",
    "palace", "panda", "peach", "pebble", "pelican", "piano", "pickle", "pillow",
    "pirate", "plum", "pony", "poplar", "potato", "pretzel", "pumpkin", "puzzle",
    "quartz", "quiver", "rabbit", "radish", "rainbow", "raven", "ribbon", "river",
    "saffron", "sapphire", "shovel", "skiff", "slipper", "spruce", "squirrel", "stable",
    "summit", "sunset", "swan", "tambourine", "tangerine", "teapot", "thimble", "thunder",
    "tiger", "toast", "tortoise", "trumpet", "tulip", "tunnel", "turtle", "umbrella",
    "violet", "volcano", "waffle", "walnut", "whale", "window", "wombat", "yacht",
    "zebra", "zephyr", "zigzag", "arch", "bark", "bean", "bolt", "bone",
    "book", "bowl", "brick", "cake", "cart", "chair", "chalk", "chess",
    "clay", "cliff", "cloud", "coin", "cork", "crane", "crown", "dawn",
    "deck", "dice", "door", "drum", "dust", "farm", "fern", "fish",
    "flag", "flask", "foam", "frost", "fruit", "gate", "gift", "glass",
    "globe", "gold", "grain", "hawk", "hay", "hive", "horn", "iron",
    "jade", "jar", "kite", "knot", "lace", "lamp", "leaf", "lime",
    "lock", "loom", "mast", "milk", "mint", "moon", "moss", "nest",
}
