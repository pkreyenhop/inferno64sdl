implement Wordle;

#
# wm/wordle — Native Limbo Wordle for Inferno
#   - 6x5 classic Wordle grid with crisp tiles & exact duplicate-letter scoring
#   - Interactive clickable QWERTY keyboard synced with physical keyboard
#   - Full 8,500+ word dictionary validation (/lib/wordle.words) + ~300 curated targets
#   - Daily puzzle mode (seeded from calendar date) & Random New Game mode
#   - Optional Hard Mode (revealed greens/yellows must be reused)
#   - Session stats (Played, Wins, Streak) and -t CLI self-test
#

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Font, Image, Point, Rect, Pointer: import draw;
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "daytime.m";
	daytime: Daytime;
include "tk.m";
include "wmclient.m";
	wmclient: Wmclient;
	Window: import wmclient;
include "keyboard.m";

Wordle: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

# Tile / key evaluation states (ordered by priority for keyboard coloring)
ST_NONE, ST_ABSENT, ST_PRESENT, ST_CORRECT: con iota;

# Layout
BAR_H:  con 44;
STAT_H: con 28;

# Palette (crisp Wordle light theme)
C_BG:       con int 16rfafafaff;
C_BARBG:    con int 16rf4f4f5ff;
C_BORDER:   con int 16rd4d4d8ff;
C_TILEBDR:  con int 16rd4d4d8ff;
C_TILEACT:  con int 16r52525bff;
C_INK:      con int 16r09090bff;
C_WHITE:    con int 16rffffffff;
C_MUTED:    con int 16r71717aff;
C_KEYBG:    con int 16re4e4e7ff;
C_GREEN:    con int 16r538d4eff;
C_YELLOW:   con int 16rb59f3bff;
C_GRAY:     con int 16r787c7eff;
C_ACCENT:   con int 16r2563ebff;
C_ACCENTBG: con int 16rdbeafeff;
C_ACCENTFG: con int 16r1d4ed8ff;
C_TOASTBG:  con int 16r18181bff;

# Globals
display: ref Display;
f_ui, f_uibd, f_tile, f_key: ref Font;

c_bg, c_barbg, c_border, c_tilebdr, c_tileact: ref Image;
c_ink, c_white, c_muted, c_keybg: ref Image;
c_green, c_yellow, c_gray, c_accent, c_accentbg, c_accentfg, c_toastbg: ref Image;

bufimg: ref Image;
bufw := 0;
bufh := 0;

# Dictionary & target words
dict: array of string;
targets: array of string;
rng_seed := 135792468;

# Game state
target := "crane";
grid_ch: array of array of int;		# [6][5] uppercase 'A'-'Z' or 0
grid_st: array of array of int;		# [6][5] ST_*
key_st: array of int;			# [26] ST_* for 'A'..'Z'
cur_row := 0;
cur_col := 0;
game_state := 0;			# 0=playing, 1=won, 2=lost
hard_mode := 0;
daily_mode := 0;
toast_msg := "";

# Session stats
played := 0;
wins := 0;
streak := 0;
best_streak := 0;

# Toolbar hit rects
r_new, r_daily, r_hard: Rect;

# On-screen keyboard hit rects
KeyHit: adt {
	ch: int;	# 'A'..'Z', 13=ENTER, 8=DEL
	r: Rect;
};
key_hits: array of KeyHit;
n_key_hits := 0;

KB_ROWS := array[] of {
	"QWERTYUIOP",
	"ASDFGHJKL",
	"ZXCVBNM",
};

init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	sys->pctl(Sys->NEWPGRP, nil);
	bufio = load Bufio Bufio->PATH;
	daytime = load Daytime Daytime->PATH;

	init_targets();
	load_dict("/lib/wordle.words");

	if(argv != nil && tl argv != nil && hd tl argv == "-t"){
		run_selftest();
		return;
	}

	draw = load Draw Draw->PATH;
	wmclient = load Wmclient Wmclient->PATH;
	if(draw == nil || wmclient == nil){
		sys->fprint(sys->fildes(2), "wordle: cannot load draw/wmclient\n");
		raise "fail:load";
	}
	wmclient->init();
	if(ctxt == nil)
		ctxt = wmclient->makedrawcontext();
	if(ctxt == nil){
		sys->fprint(sys->fildes(2), "wordle: no draw context\n");
		raise "fail:nodraw";
	}
	display = ctxt.display;
	rng_seed = sys->millisec() ^ 16r2f6e2b1;
	init_resources();
	start_game(0);

	win := wmclient->window(ctxt, "Wordle", Wmclient->Appl);
	sz := win.displayr.size();
	ww := 480;
	wh := 660;
	if(ww > sz.x - 40) ww = sz.x - 40;
	if(wh > sz.y - 60) wh = sz.y - 60;
	win.reshape(((0, 0), (ww, wh)));
	win.onscreen("place");
	win.startinput("kbd" :: "ptr" :: nil);

	redraw(win);

	prev_b := 0;
	for(;;) alt {
	ctl := <-win.ctl or
	ctl = <-win.ctxt.ctl =>
		if(ctl == "exit"){
			win.wmctl("exit");
			exit;
		}
		oldimg := win.image;
		win.wmctl(ctl);
		if(win.image != nil && (win.image != oldimg || win.image.r.dx() != bufw || win.image.r.dy() != bufh))
			redraw(win);

	p := <-win.ctxt.ptr =>
		if(win.pointer(*p))
			break;
		if(win.image == nil)
			break;
		if((p.buttons & 1) != 0 && (prev_b & 1) == 0)
			handle_click(win, p.xy);
		prev_b = p.buttons;

	k := <-win.ctxt.kbd =>
		handle_key(win, k);
	}
}

init_resources()
{
	f_ui = Font.open(display, "/fonts/vera/vera/vera.14.font");
	if(f_ui == nil) f_ui = Font.open(display, "/fonts/pelm/unicode.8.font");
	f_uibd = Font.open(display, "/fonts/vera/verabd/verabd.14.font");
	if(f_uibd == nil) f_uibd = f_ui;
	f_tile = Font.open(display, "/fonts/vera/verabd/verabd.20.font");
	if(f_tile == nil) f_tile = f_uibd;
	f_key = Font.open(display, "/fonts/vera/verabd/verabd.14.font");
	if(f_key == nil) f_key = f_uibd;

	c_bg       = display.color(C_BG);
	c_barbg    = display.color(C_BARBG);
	c_border   = display.color(C_BORDER);
	c_tilebdr  = display.color(C_TILEBDR);
	c_tileact  = display.color(C_TILEACT);
	c_ink      = display.color(C_INK);
	c_white    = display.color(C_WHITE);
	c_muted    = display.color(C_MUTED);
	c_keybg    = display.color(C_KEYBG);
	c_green    = display.color(C_GREEN);
	c_yellow   = display.color(C_YELLOW);
	c_gray     = display.color(C_GRAY);
	c_accent   = display.color(C_ACCENT);
	c_accentbg = display.color(C_ACCENTBG);
	c_accentfg = display.color(C_ACCENTFG);
	c_toastbg  = display.color(C_TOASTBG);

	key_hits = array[32] of KeyHit;
}

# --- Word Lists & Validation ---

init_targets()
{
	targets = array[] of {
		"about", "above", "actor", "acute", "admit", "adopt", "adult", "after", "again", "agent",
		"agree", "ahead", "alarm", "album", "alert", "alike", "alive", "allow", "alone", "along",
		"alter", "amber", "among", "angel", "anger", "angle", "angry", "apart", "apple", "apply",
		"arena", "argue", "arise", "armor", "array", "arrow", "aside", "asset", "audio", "audit",
		"avoid", "award", "aware", "badge", "badly", "baker", "basic", "basin", "basis", "beach",
		"beard", "beast", "begin", "being", "below", "bench", "berry", "birth", "black", "blade",
		"blame", "blank", "blast", "blaze", "bleed", "blend", "bless", "blind", "blink", "block",
		"blood", "bloom", "board", "boast", "bonus", "boost", "booth", "bound", "brain", "brake",
		"brand", "brave", "bread", "break", "breed", "brick", "bride", "brief", "bring", "brisk",
		"broad", "broke", "brook", "brown", "brush", "build", "built", "bunch", "burst", "cabin",
		"cable", "camel", "canal", "candy", "cargo", "carry", "carve", "catch", "cause", "cedar",
		"chain", "chair", "chalk", "champ", "chant", "chaos", "charm", "chart", "chase", "cheap",
		"cheat", "check", "cheek", "cheer", "chess", "chest", "chief", "child", "chili", "chill",
		"chimp", "china", "choir", "chord", "chose", "chunk", "cider", "cigar", "civic", "civil",
		"claim", "clamp", "clash", "clasp", "class", "clean", "clear", "clerk", "click", "cliff",
		"climb", "cling", "cloak", "clock", "clone", "close", "cloth", "cloud", "clown", "coach",
		"coast", "cobra", "cocoa", "comet", "comic", "coral", "couch", "cough", "could", "count",
		"court", "cover", "craft", "crane", "crash", "crate", "crave", "crawl", "craze", "crazy",
		"creak", "cream", "creek", "creep", "crest", "crisp", "crook", "cross", "crowd", "crown",
		"crude", "cruel", "crush", "crust", "cubic", "curry", "curse", "curve", "cycle", "daily",
		"dairy", "daisy", "dance", "debut", "decay", "decor", "decoy", "delay", "delta", "delve",
		"demon", "dense", "depot", "depth", "derby", "devil", "diary", "digit", "diner", "dirty",
		"disco", "ditch", "diver", "dizzy", "dodge", "donor", "donut", "doubt", "dough", "dozen",
		"draft", "drain", "drake", "drama", "drank", "drape", "drawl", "drawn", "dread", "dream",
		"dress", "dried", "drift", "drill", "drink", "drive", "drone", "drool", "droop", "drown",
		"drunk", "dryer", "dwarf", "dwell", "eager", "eagle", "early", "earth", "easel", "ebony",
		"edict", "eight", "elbow", "elder", "elect", "elite", "elope", "elude", "email", "ember",
		"empty", "enact", "ended", "enemy", "enjoy", "ennui", "ensue", "enter", "entry", "envoy",
		"epoch", "equal", "equip", "erase", "erect", "erode", "error", "erupt", "essay", "ether",
		"ethic", "evade", "event", "every", "evict", "evoke", "exact", "exalt", "excel", "exert",
		"exile", "exist", "expel", "extra", "exult", "fable", "facet", "faint", "fairy", "faith",
		"false", "fancy", "farce", "fatal", "fatty", "fault", "fauna", "favor", "feast", "feign",
		"fella", "felon", "femur", "fence", "feral", "ferry", "fetch", "fever", "fewer", "fiber",
		"field", "fiend", "fiery", "fifth", "fifty", "fight", "filth", "final", "finch", "finer",
		"first", "fishy", "fixer", "fizzy", "fjord", "flack", "flail", "flair", "flake", "flame",
		"flank", "flare", "flash", "flask", "fleck", "fleet", "flesh", "flick", "flier", "fling",
		"flint", "flirt", "float", "flock", "flood", "floor", "flora", "floss", "flour", "flout",
		"flown", "fluff", "fluid", "fluke", "flume", "flung", "flunk", "flush", "flute", "foamy",
		"focal", "focus", "foggy", "foist", "folio", "folly", "foray", "force", "forge", "forgo",
		"forte", "forth", "forty", "forum", "found", "foyer", "frail", "frame", "frank", "fraud",
		"freak", "freed", "fresh", "friar", "fried", "frill", "frisk", "fritz", "frock", "frond",
		"front", "frost", "froth", "frown", "froze", "fruit", "fudge", "fugue", "fully", "fungi",
		"funky", "funny", "furor", "furry", "fussy", "fuzzy", "gaffe", "gaily", "gamer", "gamma",
		"gamut", "gassy", "gaudy", "gauge", "gaunt", "gauze", "gavel", "gawky", "gazer", "gecko",
		"geeky", "geese", "genie", "genre", "ghost", "ghoul", "giant", "giddy", "girth", "given",
		"giver", "glade", "gland", "glare", "glass", "glaze", "gleam", "glean", "glide", "glint",
		"gloat", "globe", "gloom", "glory", "gloss", "glove", "glyph", "gnash", "gnome", "godly",
		"going", "golem", "golly", "gonad", "goner", "goody", "gooey", "goofy", "goose", "gorge",
		"gouge", "gourd", "grace", "grade", "graft", "grail", "grain", "grand", "grant", "grape",
		"graph", "grasp", "grass", "grate", "grave", "gravy", "graze", "great", "greed", "green",
		"greet", "grief", "grill", "grime", "grimy", "grind", "gripe", "groan", "groin", "groom",
		"grope", "gross", "group", "grout", "grove", "growl", "grown", "gruel", "gruff", "grunt",
		"guard", "guava", "guess", "guest", "guide", "guild", "guile", "guilt", "guise", "gulch",
		"gully", "gumbo", "gummy", "guppy", "gusto", "gusty", "gypsy", "habit", "hairy", "halve",
		"handy", "happy", "hardy", "harem", "harpy", "harry", "harsh", "haste", "hasty", "hatch",
		"hater", "haunt", "haute", "haven", "havoc", "hazel", "heady", "heard", "heart", "heath",
		"heave", "heavy", "hedge", "hefty", "heist", "helix", "hello", "hence", "heron", "hilly",
		"hinge", "hippo", "hippy", "hitch", "hoard", "hobby", "hoist", "holly", "homer", "honey",
		"honor", "horde", "horny", "horse", "hotel", "hotly", "hound", "house", "hovel", "hover",
		"howdy", "human", "humid", "humor", "humph", "humus", "hunch", "hunky", "hurry", "husky",
		"hussy", "hutch", "hydro", "hyena", "hymen", "hyper", "icily", "icing", "ideal", "idiom",
		"idiot", "idler", "idyll", "igloo", "iliac", "image", "imbue", "impel", "imply", "inane",
		"inbox", "incur", "index", "inept", "inert", "infer", "ingot", "inlay", "inlet", "inner",
		"input", "inter", "intro", "ionic", "irate", "irony", "islet", "issue", "itchy", "ivory",
		"jaunt", "jazzy", "jelly", "jerky", "jetty", "jewel", "jiffy", "joint", "joist", "joker",
		"jolly", "joust", "judge", "juice", "juicy", "jumbo", "jumpy", "junta", "junto", "juror",
		"kappa", "karma", "kayak", "kebab", "khaki", "kinky", "kiosk", "kitty", "knack", "knave",
		"knead", "kneed", "kneel", "knelt", "knife", "knock", "knoll", "known", "koala", "krill",
		"label", "labor", "laden", "ladle", "lager", "lance", "lanky", "lapel", "lapse", "large",
		"larva", "lasso", "latch", "later", "lathe", "latte", "laugh", "layer", "leach", "leafy",
		"leaky", "leant", "leapt", "learn", "lease", "leash", "least", "leave", "ledge", "leech",
		"leery", "lefty", "legal", "leggy", "lemon", "lemur", "leper", "level", "lever", "libel",
		"liege", "light", "liken", "lilac", "limbo", "limit", "linen", "liner", "lingo", "lipid",
		"lithe", "liver", "livid", "llama", "loamy", "loath", "lobby", "local", "locus", "lodge",
		"lofty", "logic", "login", "loopy", "loose", "lorry", "loser", "louse", "lousy", "lover",
		"lower", "lowly", "loyal", "lucid", "lucky", "lumen", "lumpy", "lunar", "lunch", "lunge",
		"lupus", "lurch", "lurid", "lusty", "lying", "lymph", "lyric", "macaw", "macho", "macro",
		"madam", "madly", "mafia", "magic", "magma", "maize", "major", "maker", "mambo", "mamma",
		"mammy", "manga", "mange", "mango", "mangy", "mania", "manic", "manly", "manor", "maple",
		"march", "marry", "marsh", "mason", "masse", "match", "matey", "mauve", "maxim", "maybe",
		"mayor", "mealy", "meant", "meaty", "mecca", "medal", "media", "medic", "melee", "melon",
		"mercy", "merge", "merit", "merry", "metal", "meter", "metro", "micro", "midge", "midst",
		"might", "milky", "mimic", "mince", "miner", "minim", "minor", "minty", "minus", "mirth",
		"miser", "missy", "mocha", "modal", "model", "modem", "mogul", "moist", "molar", "moldy",
		"money", "month", "moody", "moose", "moral", "moron", "morph", "mossy", "motel", "motif",
		"motor", "motto", "moult", "mound", "mount", "mourn", "mouse", "mouth", "mover", "movie",
		"mower", "mucky", "mucus", "muddy", "mulch", "mummy", "munch", "mural", "murky", "mushy",
		"music", "musky", "musty", "myrrh", "nadir", "naive", "nanny", "nasal", "nasty", "natal",
		"naval", "navel", "needy", "neigh", "nerdy", "nerve", "never", "newer", "newly", "nicer",
		"niche", "niece", "night", "ninja", "ninny", "ninth", "noble", "nobly", "noise", "noisy",
		"nomad", "noose", "north", "nosey", "notch", "novel", "nudge", "nurse", "nutty", "nylon",
		"nymph", "oaken", "obese", "occur", "ocean", "octal", "octet", "odder", "oddly", "offal",
		"offer", "often", "olden", "older", "olive", "ombre", "omega", "onion", "onset", "opera",
		"opine", "opium", "optic", "orbit", "order", "organ", "other", "otter", "ought", "ounce",
		"outdo", "outer", "outgo", "ovary", "ovate", "overt", "ovine", "ovoid", "owing", "owner",
		"oxide", "ozone", "paddy", "pagan", "paint", "paler", "palsy", "panel", "panic", "pansy",
		"papal", "paper", "parer", "parka", "parry", "parse", "party", "pasta", "paste", "pasty",
		"patch", "patio", "patsy", "patty", "pause", "payee", "payer", "peace", "peach", "pearl",
		"pecan", "pedal", "penal", "pence", "penne", "penny", "perch", "peril", "perky", "pesky",
		"pesto", "petal", "petty", "phase", "phone", "phony", "photo", "piano", "picky", "piece",
		"piety", "piggy", "pilot", "pinch", "piney", "pinky", "pinto", "piper", "pique", "pitch",
		"pithy", "pivot", "pixel", "pixie", "pizza", "place", "plaid", "plain", "plait", "plane",
		"plank", "plant", "plate", "plaza", "plead", "pleat", "plied", "plier", "pluck", "plumb",
		"plume", "plump", "plunk", "plush", "poesy", "point", "poise", "poker", "polar", "polka",
		"polyp", "pooch", "poppy", "porch", "poser", "posit", "posse", "pouch", "pound", "pouty",
		"power", "prank", "prawn", "preen", "press", "price", "prick", "pride", "pried", "prime",
		"primo", "print", "prior", "prism", "privy", "prize", "probe", "prone", "prong", "proof",
		"prose", "proud", "prove", "prowl", "proxy", "prude", "prune", "psalm", "pubic", "pudgy",
		"puffy", "pulpy", "pulse", "punch", "pupil", "puppy", "puree", "purer", "purge", "purse",
		"pushy", "putty", "pygmy", "quack", "quail", "quake", "qualm", "quark", "quart", "quash",
		"quasi", "queen", "queer", "quell", "query", "quest", "queue", "quick", "quiet", "quill",
		"quilt", "quirk", "quite", "quota", "quote", "quoth", "rabbi", "rabid", "racer", "radar",
		"radii", "radio", "rainy", "raise", "rajah", "rally", "ralph", "ramen", "ranch", "randy",
		"range", "rapid", "rarer", "raspy", "ratio", "ratty", "raven", "rayon", "razor", "reach",
		"react", "ready", "realm", "rearm", "rebar", "rebel", "rebus", "rebut", "recap", "recur",
		"recut", "reedy", "refer", "refit", "regal", "rehab", "reign", "relax", "relay", "relic",
		"remit", "renal", "renew", "repay", "repel", "reply", "rerun", "reset", "resin", "retch",
		"retro", "retry", "reuse", "revel", "revue", "rhino", "rhyme", "rider", "ridge", "rifle",
		"right", "rigid", "rigor", "rinse", "ripen", "riper", "risen", "riser", "risky", "rival",
		"river", "rivet", "roach", "roast", "robin", "robot", "rocky", "rodeo", "roger", "rogue",
		"roomy", "roost", "rotor", "rouge", "rough", "round", "rouse", "route", "rover", "rowdy",
		"rower", "royal", "ruddy", "ruder", "rugby", "ruler", "rumba", "rumor", "rupee", "rural",
		"rusty", "sadly", "safer", "saint", "salad", "sally", "salon", "salsa", "salty", "salve",
		"salvo", "sandy", "saner", "sappy", "sassy", "satin", "satyr", "sauce", "saucy", "sauna",
		"saute", "savor", "savoy", "savvy", "scald", "scale", "scalp", "scaly", "scamp", "scant",
		"scare", "scarf", "scary", "scene", "scent", "scion", "scoff", "scold", "scone", "scoop",
		"scope", "score", "scorn", "scour", "scout", "scowl", "scram", "scrap", "scree", "screw",
		"scrub", "scrum", "scuba", "sedan", "seedy", "segue", "seize", "semen", "sense", "sepia",
		"serif", "serum", "serve", "setup", "seven", "sever", "sewer", "shack", "shade", "shady",
		"shaft", "shake", "shaky", "shale", "shall", "shalt", "shame", "shank", "shape", "shard",
		"share", "shark", "sharp", "shave", "shawl", "shear", "sheen", "sheep", "sheer", "sheet",
		"sheik", "shelf", "shell", "shied", "shift", "shine", "shiny", "shire", "shirk", "shirt",
		"shoal", "shock", "shone", "shook", "shoot", "shore", "shorn", "short", "shout", "shove",
		"shown", "showy", "shrew", "shrub", "shrug", "shuck", "shunt", "shush", "shyly", "siege",
		"sieve", "sight", "sigma", "silky", "silly", "since", "sinew", "singe", "siren", "sissy",
		"sixth", "sixty", "skate", "skier", "skiff", "skill", "skimp", "skirt", "skulk", "skull",
		"skunk", "slack", "slain", "slang", "slant", "slash", "slate", "sleek", "sleep", "sleet",
		"slept", "slice", "slick", "slide", "slime", "slimy", "sling", "slink", "sloop", "slope",
		"slosh", "sloth", "slump", "slung", "slunk", "slurp", "slush", "slyly", "smack", "small",
		"smart", "smash", "smear", "smell", "smelt", "smile", "smirk", "smite", "smith", "smock",
		"smoke", "smoky", "smote", "snack", "snail", "snake", "snaky", "snare", "snarl", "sneak",
		"sneer", "snide", "sniff", "snipe", "snoop", "snore", "snort", "snout", "snowy", "snuck",
		"snuff", "soapy", "sober", "soggy", "solar", "solid", "solve", "sonar", "sonic", "sooth",
		"sooty", "sorry", "sound", "south", "sower", "space", "spade", "spank", "spare", "spark",
		"spasm", "spawn", "speak", "spear", "speck", "speed", "spell", "spelt", "spend", "spent",
		"sperm", "spice", "spicy", "spied", "spiel", "spike", "spiky", "spill", "spilt", "spine",
		"spiny", "spire", "spite", "splat", "split", "spoil", "spoke", "spoof", "spook", "spool",
		"spoon", "spore", "sport", "spout", "spray", "spree", "sprig", "spunk", "spurn", "spurt",
		"squad", "squat", "squib", "stack", "staff", "stage", "staid", "stain", "stair", "stake",
		"stale", "stalk", "stall", "stamp", "stand", "stank", "stare", "stark", "start", "stash",
		"state", "stave", "stead", "steak", "steal", "steam", "steed", "steel", "steep", "steer",
		"stein", "stern", "stick", "stiff", "still", "stilt", "sting", "stink", "stint", "stock",
		"stoic", "stoke", "stole", "stomp", "stone", "stony", "stood", "stool", "stoop", "store",
		"stork", "storm", "story", "stout", "stove", "strap", "straw", "stray", "strip", "strut",
		"stuck", "study", "stuff", "stump", "stung", "stunk", "stunt", "style", "suave", "sugar",
		"suing", "suite", "sulky", "sully", "sumac", "sunny", "super", "surer", "surge", "surly",
		"sushi", "swami", "swamp", "swarm", "swash", "swath", "swear", "sweat", "sweep", "sweet",
		"swell", "swept", "swift", "swill", "swine", "swing", "swirl", "swish", "swoon", "swoop",
		"sword", "swore", "sworn", "swung", "synod", "syrup", "tabby", "table", "taboo", "tacit",
		"tacky", "taffy", "taint", "taken", "taker", "tally", "talon", "tamer", "tango", "tangy",
		"taper", "tapir", "tardy", "tarot", "taste", "tasty", "tatty", "taunt", "tawny", "teach",
		"teary", "tease", "teddy", "teeth", "tempo", "tenet", "tenor", "tense", "tenth", "tepee",
		"tepid", "terra", "terse", "testy", "thank", "theft", "their", "theme", "there", "these",
		"theta", "thick", "thief", "thigh", "thing", "think", "third", "thong", "thorn", "those",
		"three", "threw", "throb", "throw", "thrum", "thumb", "thump", "thyme", "tiara", "tibia",
		"tidal", "tiger", "tight", "tilde", "timer", "timid", "tipsy", "titan", "tithe", "title",
		"toast", "today", "toddy", "token", "tonal", "tonga", "tonic", "tooth", "topaz", "topic",
		"torch", "torso", "torus", "total", "totem", "touch", "tough", "towel", "tower", "toxic",
		"toxin", "trace", "track", "tract", "trade", "trail", "train", "trait", "tramp", "trash",
		"trawl", "tread", "treat", "trend", "triad", "trial", "tribe", "trice", "trick", "tried",
		"tripe", "trite", "troll", "troop", "trope", "trout", "trove", "truce", "truck", "truer",
		"truly", "trump", "trunk", "truss", "trust", "truth", "tryst", "tubal", "tuber", "tulip",
		"tulle", "tumor", "tunic", "turbo", "tutor", "twang", "tweak", "tweed", "tweet", "twice",
		"twine", "twirl", "twist", "twixt", "tying", "udder", "ulcer", "ultra", "umbra", "uncle",
		"uncut", "under", "undid", "undue", "unfed", "unfit", "unify", "union", "unite", "unity",
		"unlit", "unmet", "unset", "untie", "until", "unwed", "unzip", "upper", "upset", "urban",
		"urine", "usage", "usher", "using", "usual", "usurp", "utile", "utter", "vague", "valet",
		"valid", "valor", "value", "valve", "vapid", "vapor", "vault", "vaunt", "vegan", "venom",
		"venue", "verge", "verse", "verso", "verve", "vicar", "video", "vigil", "vigor", "villa",
		"vinyl", "viola", "viper", "viral", "virus", "visit", "visor", "vista", "vital", "vivid",
		"vixen", "vocal", "vodka", "vogue", "voice", "voila", "vomit", "voter", "vouch", "vowel",
		"vying", "wacky", "wafer", "wager", "wagon", "waist", "waive", "waltz", "warty", "waste",
		"watch", "water", "waver", "waxen", "weary", "weave", "wedge", "weedy", "weigh", "weird",
		"welch", "welsh", "whack", "whale", "wharf", "wheat", "wheel", "whelp", "where", "which",
		"whiff", "while", "whine", "whiny", "whirl", "whisk", "white", "whole", "whoop", "whose",
		"widen", "wider", "widow", "width", "wield", "wight", "willy", "wimpy", "wince", "winch",
		"windy", "wiser", "wispy", "witch", "witty", "woken", "woman", "women", "woody", "wooer",
		"wooly", "woozy", "wordy", "world", "worry", "worse", "worst", "worth", "would", "wound",
		"woven", "wrack", "wrath", "wreak", "wreck", "wrest", "wring", "wrist", "write", "wrong",
		"wrote", "wrung", "wryly", "yacht", "yearn", "yeast", "yield", "young", "youth", "zebra",
		"zesty", "zonal"
	};
}

load_dict(path: string)
{
	if(bufio == nil)
		return;
	b := bufio->open(path, Bufio->OREAD);
	if(b == nil)
		return;
	ws: list of string;
	n := 0;
	while((line := b.gets('\n')) != nil){
		while(len line > 0 && (line[len line - 1] == '\n' || line[len line - 1] == '\r'))
			line = line[0:len line - 1];
		if(len line == 5){
			ws = line :: ws;
			n++;
		}
	}
	b.close();
	if(n == 0)
		return;
	dict = array[n] of string;
	for(i := n - 1; i >= 0; i--){
		dict[i] = hd ws;
		ws = tl ws;
	}
}

is_valid_word(w: string): int
{
	if(len w != 5)
		return 0;
	# Binary search in sorted /lib/wordle.words
	if(dict != nil && len dict > 0){
		lo := 0;
		hi := len dict - 1;
		while(lo <= hi){
			mid := (lo + hi) / 2;
			if(dict[mid] == w)
				return 1;
			if(dict[mid] < w)
				lo = mid + 1;
			else
				hi = mid - 1;
		}
	}
	# Also check curated targets list (fallback if dict missing or word only in targets)
	for(i := 0; i < len targets; i++)
		if(targets[i] == w)
			return 1;
	return 0;
}

# --- Core Wordle Scoring Engine ---

# Two-pass exact Wordle evaluation (handles duplicate letters accurately)
score_guess(guess, ans: string): array of int
{
	res := array[5] of int;
	rem := array[26] of int;
	for(i := 0; i < 26; i++) rem[i] = 0;
	for(i = 0; i < 5; i++){
		res[i] = ST_ABSENT;
		c := ans[i] - 'a';
		if(c >= 0 && c < 26)
			rem[c]++;
	}
	# Pass 1: exact matches (green)
	for(i = 0; i < 5; i++){
		if(guess[i] == ans[i]){
			res[i] = ST_CORRECT;
			c := guess[i] - 'a';
			if(c >= 0 && c < 26)
				rem[c]--;
		}
	}
	# Pass 2: misplaced matches (yellow)
	for(i = 0; i < 5; i++){
		if(res[i] == ST_CORRECT)
			continue;
		c := guess[i] - 'a';
		if(c >= 0 && c < 26 && rem[c] > 0){
			res[i] = ST_PRESENT;
			rem[c]--;
		}
	}
	return res;
}

# Hard mode check against all previous guesses
check_hard_mode(guess: string): string
{
	if(!hard_mode || cur_row == 0)
		return nil;
	for(r := 0; r < cur_row; r++){
		# Green letters must be in exact position
		for(c := 0; c < 5; c++){
			if(grid_st[r][c] == ST_CORRECT){
				want := grid_ch[r][c] + ('a' - 'A');
				if(guess[c] != want)
					return sys->sprint("Position %d must be %c", c + 1, grid_ch[r][c]);
			}
		}
		# Yellow letters must appear somewhere in guess
		for(c = 0; c < 5; c++){
			if(grid_st[r][c] == ST_PRESENT){
				want := grid_ch[r][c] + ('a' - 'A');
				found := 0;
				for(k := 0; k < 5; k++)
					if(guess[k] == want)
						found = 1;
				if(!found)
					return sys->sprint("Guess must contain %c", grid_ch[r][c]);
			}
		}
	}
	return nil;
}

next_rand(): int
{
	rng_seed = (rng_seed * 1103515245 + 12345) & 16r7fffffff;
	return (rng_seed >> 16) & 16r7fff;
}

start_game(daily: int)
{
	daily_mode = daily;
	grid_ch = array[6] of array of int;
	grid_st = array[6] of array of int;
	for(r := 0; r < 6; r++){
		grid_ch[r] = array[5] of int;
		grid_st[r] = array[5] of int;
		for(c := 0; c < 5; c++){
			grid_ch[r][c] = 0;
			grid_st[r][c] = ST_NONE;
		}
	}
	key_st = array[26] of int;
	for(i := 0; i < 26; i++)
		key_st[i] = ST_NONE;

	cur_row = 0;
	cur_col = 0;
	game_state = 0;
	toast_msg = "";

	if(daily && daytime != nil){
		tm := daytime->local(daytime->now());
		seed := (tm.year * 1009 + tm.yday * 37 + 17) & 16r7fffffff;
		target = targets[seed % len targets];
		toast_msg = sys->sprint("Daily #%d", tm.yday + 1);
	} else {
		target = targets[next_rand() % len targets];
	}
}

submit_guess()
{
	if(game_state != 0)
		return;
	if(cur_col < 5){
		toast_msg = "Not enough letters";
		return;
	}
	guess := "";
	for(c := 0; c < 5; c++)
		guess[c] = grid_ch[cur_row][c] + ('a' - 'A');

	if(!is_valid_word(guess)){
		toast_msg = "Not in word list";
		return;
	}
	herr := check_hard_mode(guess);
	if(herr != nil){
		toast_msg = herr;
		return;
	}

	sc := score_guess(guess, target);
	all_ok := 1;
	for(c = 0; c < 5; c++){
		grid_st[cur_row][c] = sc[c];
		if(sc[c] != ST_CORRECT)
			all_ok = 0;
		ki := grid_ch[cur_row][c] - 'A';
		if(ki >= 0 && ki < 26 && sc[c] > key_st[ki])
			key_st[ki] = sc[c];
	}

	cur_row++;
	cur_col = 0;
	toast_msg = "";

	if(all_ok){
		game_state = 1;
		played++;
		wins++;
		streak++;
		if(streak > best_streak)
			best_streak = streak;
		praise := array[] of { "Genius!", "Magnificent!", "Impressive!", "Splendid!", "Great!", "Phew!" };
		toast_msg = praise[cur_row - 1] + "  (Enter for new game)";
	} else if(cur_row >= 6){
		game_state = 2;
		played++;
		streak = 0;
		toast_msg = sys->sprint("Answer: %s  (Enter for new game)", to_upper(target));
	}
}

to_upper(s: string): string
{
	out := "";
	for(i := 0; i < len s; i++){
		c := s[i];
		if(c >= 'a' && c <= 'z')
			c = c - 'a' + 'A';
		out[i] = c;
	}
	return out;
}

# --- Rendering ---

draw_pill(dst: ref Image, x, y: int, label: string, active: int): Rect
{
	pad := 10;
	tw := f_uibd.width(label);
	h := 26;
	w := tw + pad * 2;
	r := Rect((x, y), (x + w, y + h));
	bg := c_barbg;
	fg := c_ink;
	bdr := c_border;
	if(active){
		bg = c_accentbg;
		fg = c_accentfg;
		bdr = c_accent;
	}
	dst.draw(r, bg, nil, (0, 0));
	dst.border(r, 1, bdr, (0, 0));
	ty := y + (h - f_uibd.height) / 2;
	dst.text((x + pad, ty), fg, (0, 0), f_uibd, label);
	return r;
}

state_color(st: int): ref Image
{
	case st {
	ST_CORRECT => return c_green;
	ST_PRESENT => return c_yellow;
	ST_ABSENT  => return c_gray;
	*          => return c_keybg;
	}
}

redraw(win: ref Window)
{
	if(win.image == nil)
		return;
	wr := win.image.r;
	w := wr.dx();
	h := wr.dy();
	if(w < 260 || h < 360)
		return;

	if(bufimg == nil || bufw != w || bufh != h){
		bufimg = display.newimage(Rect((0, 0), (w, h)), win.image.chans, 0, Draw->White);
		if(bufimg == nil)
			return;
		bufw = w;
		bufh = h;
	}

	# Full background
	bufimg.draw(Rect((0, 0), (w, h)), c_bg, nil, (0, 0));

	# Top bar
	bufimg.draw(Rect((0, 0), (w, BAR_H)), c_barbg, nil, (0, 0));
	bufimg.draw(Rect((0, BAR_H - 1), (w, BAR_H)), c_border, nil, (0, 0));

	title_s := "WORDLE";
	ty := (BAR_H - f_tile.height) / 2;
	bufimg.text((14, ty), c_ink, (0, 0), f_tile, title_s);

	by := (BAR_H - 26) / 2;
	bx := w - 12;
	# Draw right-aligned pills: Hard, Daily, New
	hw := f_uibd.width("Hard") + 20;
	dw := f_uibd.width("Daily") + 20;
	nw := f_uibd.width("New") + 20;
	r_hard  = draw_pill(bufimg, bx - hw, by, "Hard", hard_mode);
	r_daily = draw_pill(bufimg, r_hard.min.x - 6 - dw, by, "Daily", daily_mode);
	r_new   = draw_pill(bufimg, r_daily.min.x - 6 - nw, by, "New", 0);

	# Toast banner area
	toast_y := BAR_H + 8;
	toast_h := 28;
	if(toast_msg != ""){
		tw := f_uibd.width(toast_msg) + 24;
		tx := (w - tw) / 2;
		tr := Rect((tx, toast_y), (tx + tw, toast_y + toast_h));
		bufimg.draw(tr, c_toastbg, nil, (0, 0));
		bufimg.text((tx + 12, toast_y + (toast_h - f_uibd.height) / 2), c_white, (0, 0), f_uibd, toast_msg);
	}

	# Calculate tile grid & keyboard geometry
	kb_h := 3 * 44 + 2 * 6 + 16;
	avail_h := h - STAT_H - kb_h - (toast_y + toast_h + 10);
	avail_w := w - 32;
	gap := 6;
	ts_h := (avail_h - 5 * gap) / 6;
	ts_w := (avail_w - 4 * gap) / 5;
	ts := ts_h;
	if(ts_w < ts) ts = ts_w;
	if(ts > 62) ts = 62;
	if(ts < 32) ts = 32;

	grid_px_w := 5 * ts + 4 * gap;
	grid_px_h := 6 * ts + 5 * gap;
	gx0 := (w - grid_px_w) / 2;
	gy0 := toast_y + toast_h + 10 + (avail_h - grid_px_h) / 2;
	if(gy0 < toast_y + toast_h + 8) gy0 = toast_y + toast_h + 8;

	# Draw 6x5 tiles
	for(r := 0; r < 6; r++){
		for(c := 0; c < 5; c++){
			x := gx0 + c * (ts + gap);
			y := gy0 + r * (ts + gap);
			tr := Rect((x, y), (x + ts, y + ts));
			st := grid_st[r][c];
			ch := grid_ch[r][c];

			if(st != ST_NONE){
				bufimg.draw(tr, state_color(st), nil, (0, 0));
				fg := c_white;
				if(ch != 0){
					s := ""; s[0] = ch;
					tw := f_tile.width(s);
					bufimg.text((x + (ts - tw) / 2, y + (ts - f_tile.height) / 2), fg, (0, 0), f_tile, s);
				}
			} else {
				bufimg.draw(tr, c_white, nil, (0, 0));
				bdr := c_tilebdr;
				if(ch != 0 || (r == cur_row && c == cur_col && game_state == 0))
					bdr = c_tileact;
				bufimg.border(tr, 2, bdr, (0, 0));
				if(ch != 0){
					s := ""; s[0] = ch;
					tw := f_tile.width(s);
					bufimg.text((x + (ts - tw) / 2, y + (ts - f_tile.height) / 2), c_ink, (0, 0), f_tile, s);
				}
			}
		}
	}

	# Draw on-screen QWERTY keyboard
	n_key_hits = 0;
	kh := 42;
	kgap := 5;
	kw := (w - 24 - 9 * kgap) / 10;
	if(kw > 42) kw = 42;
	if(kw < 24) kw = 24;
	ky0 := h - STAT_H - (3 * kh + 2 * kgap + 12);

	for(row := 0; row < 3; row++){
		letters := KB_ROWS[row];
		nkeys := len letters;
		extra := 0;
		sp_w := kw * 15 / 10;
		if(sp_w < 46) sp_w = 46;
		if(row == 2) extra = 2 * sp_w + 2 * kgap;
		row_w := nkeys * kw + (nkeys - 1) * kgap + extra;
		kx := (w - row_w) / 2;
		ky := ky0 + row * (kh + kgap);

		if(row == 2){
			er := Rect((kx, ky), (kx + sp_w, ky + kh));
			bufimg.draw(er, c_keybg, nil, (0, 0));
			tw := f_key.width("ENT");
			bufimg.text((kx + (sp_w - tw) / 2, ky + (kh - f_key.height) / 2), c_ink, (0, 0), f_key, "ENT");
			key_hits[n_key_hits++] = KeyHit(13, er);
			kx += sp_w + kgap;
		}

		for(j := 0; j < nkeys; j++){
			ch := letters[j];
			kr := Rect((kx, ky), (kx + kw, ky + kh));
			st := key_st[ch - 'A'];
			bg := state_color(st);
			fg := c_ink;
			if(st != ST_NONE)
				fg = c_white;
			bufimg.draw(kr, bg, nil, (0, 0));
			s := ""; s[0] = ch;
			tw := f_key.width(s);
			bufimg.text((kx + (kw - tw) / 2, ky + (kh - f_key.height) / 2), fg, (0, 0), f_key, s);
			key_hits[n_key_hits++] = KeyHit(ch, kr);
			kx += kw + kgap;
		}

		if(row == 2){
			dr := Rect((kx, ky), (kx + sp_w, ky + kh));
			bufimg.draw(dr, c_keybg, nil, (0, 0));
			tw := f_key.width("DEL");
			bufimg.text((kx + (sp_w - tw) / 2, ky + (kh - f_key.height) / 2), c_ink, (0, 0), f_key, "DEL");
			key_hits[n_key_hits++] = KeyHit(8, dr);
		}
	}

	# Bottom status bar
	stat_r := Rect((0, h - STAT_H), (w, h));
	bufimg.draw(stat_r, c_barbg, nil, (0, 0));
	bufimg.draw(Rect((0, h - STAT_H), (w, h - STAT_H + 1)), c_border, nil, (0, 0));
	sy := h - STAT_H + (STAT_H - f_ui.height) / 2;
	win_pct := 0;
	if(played > 0) win_pct = wins * 100 / played;
	stat_s := sys->sprint("Played: %d  |  Win: %d%%  |  Streak: %d (Best: %d)", played, win_pct, streak, best_streak);
	bufimg.text((12, sy), c_muted, (0, 0), f_ui, stat_s);

	win.image.draw(wr, bufimg, nil, (0, 0));
	display.image.flush(Draw->Flushnow);
}

# --- Input Handling ---

in_rect(p: Point, r: Rect): int
{
	return p.x >= r.min.x && p.x < r.max.x && p.y >= r.min.y && p.y < r.max.y;
}

handle_click(win: ref Window, screen_pt: Point)
{
	local := screen_pt.sub(win.image.r.min);

	if(local.y < BAR_H){
		if(in_rect(local, r_new)){
			start_game(0);
			redraw(win);
			return;
		}
		if(in_rect(local, r_daily)){
			start_game(1);
			redraw(win);
			return;
		}
		if(in_rect(local, r_hard)){
			if(cur_row == 0 || hard_mode){
				hard_mode = !hard_mode;
				if(hard_mode) toast_msg = "Hard mode enabled";
				else toast_msg = "Hard mode disabled";
			} else {
				toast_msg = "Hard mode can only be enabled at start";
			}
			redraw(win);
			return;
		}
		return;
	}

	for(i := 0; i < n_key_hits; i++){
		if(in_rect(local, key_hits[i].r)){
			handle_key(win, key_hits[i].ch);
			return;
		}
	}
}

handle_key(win: ref Window, k: int)
{
	if(k == 17){	# Ctrl+Q
		win.wmctl("exit");
		exit;
	}
	if(game_state != 0){
		if(k == '\n' || k == '\r' || k == ' '){
			start_game(0);
			redraw(win);
		}
		return;
	}
	if(k >= 'a' && k <= 'z')
		k = k - 'a' + 'A';
	if(k >= 'A' && k <= 'Z'){
		if(cur_col < 5){
			grid_ch[cur_row][cur_col] = k;
			cur_col++;
			toast_msg = "";
			redraw(win);
		}
		return;
	}
	if(k == 8 || k == 127){	# Backspace / Delete
		if(cur_col > 0){
			cur_col--;
			grid_ch[cur_row][cur_col] = 0;
			toast_msg = "";
			redraw(win);
		}
		return;
	}
	if(k == '\n' || k == '\r'){
		submit_guess();
		redraw(win);
		return;
	}
}

# --- CLI Self-Test (-t) ---

assert_eq(label: string, got, want: int)
{
	if(got != want){
		sys->fprint(sys->fildes(2), "FAIL %s: got %d, want %d\n", label, got, want);
		raise "fail:test";
	}
}

run_selftest()
{
	# 1. All green
	s1 := score_guess("crane", "crane");
	for(i := 0; i < 5; i++)
		assert_eq("all green", s1[i], ST_CORRECT);

	# 2. Duplicate letter in guess, single in target: "speed" vs "abide"
	#    s=0, p=0, e(2)=0 (because e(3) is exact green!), e(3)=2? Wait: abide has e at 4, d at 3
	#    Let's test "speed" vs "crepe": c-r-e-p-e
	#    s(0)=absent, p(1)=present, e(2)=correct, e(3)=present, d(4)=absent
	s2 := score_guess("speed", "crepe");
	assert_eq("speed/crepe 0", s2[0], ST_ABSENT);
	assert_eq("speed/crepe 1", s2[1], ST_PRESENT);
	assert_eq("speed/crepe 2", s2[2], ST_CORRECT);
	assert_eq("speed/crepe 3", s2[3], ST_PRESENT);
	assert_eq("speed/crepe 4", s2[4], ST_ABSENT);

	# 3. Duplicate letter when second is green and target has only 1: "geese" vs "crane"
	#    g=absent, e(1)=absent, e(2)=absent, s=absent, e(4)=correct
	s3 := score_guess("geese", "crane");
	assert_eq("geese/crane 0", s3[0], ST_ABSENT);
	assert_eq("geese/crane 1", s3[1], ST_ABSENT);
	assert_eq("geese/crane 2", s3[2], ST_ABSENT);
	assert_eq("geese/crane 3", s3[3], ST_ABSENT);
	assert_eq("geese/crane 4", s3[4], ST_CORRECT);

	# 4. Duplicate yellow capped to 1: "alley" vs "apple"
	#    a=correct, l(1)=present, l(2)=absent, e=present, y=absent
	s4 := score_guess("alley", "apple");
	assert_eq("alley/apple 0", s4[0], ST_CORRECT);
	assert_eq("alley/apple 1", s4[1], ST_PRESENT);
	assert_eq("alley/apple 2", s4[2], ST_ABSENT);
	assert_eq("alley/apple 3", s4[3], ST_PRESENT);
	assert_eq("alley/apple 4", s4[4], ST_ABSENT);

	# 5. Dictionary lookup
	assert_eq("dict crane", is_valid_word("crane"), 1);
	assert_eq("dict limbo", is_valid_word("limbo"), 1);
	assert_eq("dict zzzzz", is_valid_word("zzzzz"), 0);

	# 6. Hard mode enforcement
	start_game(0);
	target = "crane";
	hard_mode = 1;
	# Simulate guess "cramp" (C=green, R=green, A=green, M=gray, P=gray)
	g := "CRAMP";
	for(c := 0; c < 5; c++) grid_ch[0][c] = g[c];
	cur_col = 5;
	submit_guess();
	assert_eq("hard mode row advanced", cur_row, 1);
	if(check_hard_mode("slate") == nil){
		sys->fprint(sys->fildes(2), "FAIL hard mode should reject 'slate'\n");
		raise "fail:test";
	}
	if(check_hard_mode("crate") != nil){
		sys->fprint(sys->fildes(2), "FAIL hard mode should accept 'crate'\n");
		raise "fail:test";
	}

	sys->print("wm/wordle -t: OK (exact duplicate scoring, %d-word dict, and hard mode verified)\n", len dict);
}
