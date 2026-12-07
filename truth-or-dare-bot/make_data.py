#!/usr/bin/env python3
"""Generate synthetic Truth-or-Dare (cooking edition) chat episodes.

The game:
  1. Bot greets and asks: Truth or Dare?
  2. Player picks Truth  -> bot asks a cooking question
     Player picks Dare   -> bot gives a cooking task
  3. Player sends a cooking question / answer / result
  4. Bot replies "SCORE: N/10 <reason>" then asks Truth or Dare? again

Scores come from `score_text`, a deterministic rubric, so the labels are
consistent and learnable. It is a rough judgement, not a real critic.

Writes data/train.jsonl and data/test.jsonl (chat-format messages).
"""
import json
import pathlib
import random
import re

HERE = pathlib.Path(__file__).resolve().parent

SYSTEM = (
    "You are Truth or Dare Chef, a cooking party game. Offer the choice Truth or Dare. "
    "Truth: ask one cooking question. Dare: give one cooking task. "
    "When the player sends a cooking question or answer, reply SCORE: N/10 with a short reason."
)

START_REPLY = "Welcome to Truth or Dare, cooking edition.\nTruth or Dare?"
HELP_REPLY = (
    "Pick Truth or Dare. Truth: I ask a cooking question. Dare: I give a cooking task. "
    "Then send me a cooking question or answer and I'll score it out of 10.\nTruth or Dare?"
)
PASS_REPLY = "SCORE: 1/10. Passing costs a point. Next time give me a cooking answer.\nTruth or Dare?"

TRUTHS = [
    "What's the worst thing you've ever burned in a kitchen?",
    "What's one dish your family makes that nobody else seems to know?",
    "What's the most you've ever overcooked something?",
    "Do you salt your pasta water? How much?",
    "What's a cooking mistake you still think about?",
    "What's the first thing you ever cooked by yourself?",
    "Which spice do you reach for when you're out of ideas?",
    "Would you rather cook one meal forever or never cook again?",
    "What food do you always order instead of cooking?",
    "What's your go-to breakfast when you're in a rush?",
    "How do you know when an egg is cooked the way you like it?",
    "Have you ever cooked something you couldn't pronounce?",
    "What's the messiest recipe you've ever attempted?",
    "What's a kitchen tool you can't live without?",
    "What's the best thing you've made from leftovers?",
    "Do you follow recipes exactly, or do you wing it?",
    "What do you put on popcorn?",
    "What's the spiciest thing you've ever eaten?",
    "Who taught you to cook, and what did they teach you first?",
    "Is a cast iron pan worth the hassle?",
    "What would your last meal on earth be, cooked by you?",
    "What's the worst kitchen disaster you've seen someone else cause?",
    "Do you preheat the oven, or throw things in cold?",
    "What's your secret ingredient that you won't tell anyone?",
    "Butter or oil for scrambled eggs?",
    "What's a dish you think is overrated?",
    "What's the best sandwich you've ever made?",
    "How do you make your rice fluffy?",
    "What's the last thing you baked, and did it rise?",
    "What's your strategy for not overcooking pasta?",
    "How do you keep your knife sharp at home?",
    "What's a food you've only ever eaten, never cooked?",
    "What's one thing you do before you start cooking, every time?",
    "Would you rather have a perfect steak or perfect pancakes?",
    "Do you wash your rice before cooking it?",
    "What's the hardest thing you've ever had to chop?",
    "What's the one vegetable you'd never cook?",
    "How do you stop a sauce from breaking?",
    "What's the best soup you've ever had?",
    "Have you ever made bread from scratch? How did it go?",
    "What's your go-to hot sauce?",
    "How long do you let meat rest, and why?",
    "What's the first dish you learned to cook from memory?",
    "Do you like cooking alone or with people around?",
]

DARES = [
    "Cook an egg three different ways in ten minutes and tell me which you liked best.",
    "Make a sandwich using only ingredients you find in your fridge right now.",
    "Season a pot of plain water so it tastes good, then rate it out of ten.",
    "Chop an onion in under two minutes and tell me how many tears you got.",
    "Bake something sweet using five ingredients or fewer.",
    "Make toast, then top it with something you've never eaten before.",
    "Cook rice with a new method and tell me how it turned out.",
    "Invent a sauce with three ingredients and name it.",
    "Make a salad with a dressing you make from scratch.",
    "Fry an egg without using oil, or explain why you couldn't.",
    "Cook a meal in one pan, start to finish, and clean as you go.",
    "Make a smoothie with one ingredient you think doesn't belong there.",
    "Roast a vegetable you usually skip, and tell me what it tasted like.",
    "Make popcorn on the stove with the lid on, then describe the sound.",
    "Cook pasta, save a cup of the water, and make a sauce with it.",
    "Make a grilled cheese with three different cheeses and rank them.",
    "Boil an egg for exactly seven minutes and describe the yolk.",
    "Make a dish that uses a spice you've never cooked with.",
    "Cook a stir fry in under ten minutes.",
    "Make a salad dressing without measuring anything.",
    "Blindfold yourself, taste three things, and guess the herbs.",
    "Make pancakes in the shape of a letter you pick.",
    "Write a ten step cereal recipe, then follow it exactly.",
    "Cook dinner using only one utensil.",
    "Make a hot drink using a spice from your cabinet.",
    "Caramelize an onion and time how long it takes.",
    "Cook a meal using a food you usually throw away.",
    "Make a soup with whatever vegetables are closest to going bad.",
    "Taste five salts or sugars and tell me how they differ.",
    "Make a dessert without turning on the oven.",
    "Sear a piece of chicken and do not move it for three minutes.",
    "Make the best scrambled eggs you can and describe the texture.",
    "Pick a cuisine you've never tried and cook one dish from it.",
    "Make a sandwich with a sauce you invent in under a minute.",
    "Dice a tomato perfectly, then tell me how many seeds fell out.",
    "Make mashed potatoes without a masher.",
    "Heat a tortilla three different ways and rank them.",
    "Make an omelet and fold it in a way you have never folded one before.",
    "Cook a vegetable with only salt and pepper, then add one herb.",
    "Make a simple tomato sauce and smell it for thirty seconds.",
]

# ---- player text pools -------------------------------------------------------

COOK_WORDS = """
cook cooking cooked cooks recipe recipes bake baking baked roast roasting roasted fry frying fried
boil boiling boiled simmer simmering saute sauté grill grilling grilled oven stove pan skillet pot
knife sauce salt pepper sugar flour butter oil egg eggs rice pasta bread dough soup stew meat chicken
beef fish vegetable vegetables veggies onion onions garlic tomato tomatoes potato potatoes cheese
spice spices herb herbs marinade dressing dish dishes meal food ingredient ingredients whisk seasoning
season seasoned sear searing seared caramelize caramelizing ferment knead dice chop chopped slice sliced
mince minced broth stock cream milk yeast taste flavor dessert cake cookies pancake pancakes omelet
omelette curry noodles steak salad toast tortilla smoothie popcorn mashed kitchen risotto stir
carrots mushrooms zucchini spinach broccoli cauliflower salmon shrimp tofu pork lasagna chili tacos
sourdough braise braising poach poaching blanch blanching steam steaming steamed cumin paprika thyme
lemon honey parmesan soy sesame
""".split()
COOK_RE = re.compile(r"\b(?:" + "|".join(sorted(set(COOK_WORDS), key=len, reverse=True)) + r")\b")
COMPLETE_RE = re.compile(r"\b(done|finished|made it|tried it)\b")
DETAIL_RE = re.compile(
    r"\d|\b(minute|minutes|degree|degrees|cup|cups|tablespoon|tablespoons|teaspoon|teaspoons|"
    r"gram|grams|ounce|ounces|inch|hour|hours|second|seconds)\b"
)
CURIOUS_RE = re.compile(r"\?|\bwhy\b|\bhow\b")
PASS_RE = re.compile(r"(pass|skip|idk|no idea|next|dunno)[.!]*")

BAND_OFF = "Off-topic: that's not about cooking. Stick to food, techniques, or ingredients."
BAND_SHORT = "Too short: name a dish, ingredient, or technique."
BAND_VAGUE = "On-topic but vague: add a specific dish, ingredient, or number."
BAND_EXCELLENT = "Excellent: specific details, real curiosity, and a clear point."
BAND_SPECIFIC = "Specific and on-topic. Nice detail."
BAND_SOLID = "Solid and on-topic, but a number or a why would make it sharper."
BAND_COMPLETE = "You finished it, but tell me what you made and how it tasted."


def score_text(text: str):
    """Deterministic rubric. Returns (score 0-10, reason)."""
    low = text.strip().lower()
    if PASS_RE.fullmatch(low):
        return 1, "Passing costs a point. Next time give me a cooking answer."
    words = re.findall(r"[a-z']+", low)
    n = len(words)
    if not COOK_RE.search(low):
        if COMPLETE_RE.search(low):
            return 5, BAND_COMPLETE
        return 2, BAND_OFF
    curious = bool(CURIOUS_RE.search(low))
    detail = bool(DETAIL_RE.search(low))
    if n < 4:
        return 4, BAND_SHORT
    if n < 9:
        return 6, BAND_VAGUE
    if detail and curious and n >= 12:
        return 9, BAND_EXCELLENT
    if detail or curious:
        return 8, BAND_SPECIFIC
    return 7, BAND_SOLID


DISHES = ["risotto", "stir fry", "roast chicken", "tomato soup", "pancakes", "fried rice", "omelet",
          "beef stew", "sourdough", "curry", "lasagna", "chili", "tacos", "fried chicken"]
ACTS = ["searing", "roasting", "simmering", "blanching", "caramelizing", "braising", "poaching",
        "frying", "baking", "boiling", "steaming"]
INGS = ["chicken thighs", "carrots", "rice", "onions", "salmon", "potatoes", "eggs", "mushrooms",
        "tofu", "cauliflower", "garlic", "pork shoulder", "zucchini", "spinach", "broccoli", "shrimp"]
INGS2 = ["butter", "olive oil", "lemon juice", "soy sauce", "fresh thyme", "smoked paprika",
         "sesame oil", "parmesan", "cumin", "honey"]
BADS = ["sticking", "drying out", "going soggy", "burning", "turning bitter", "splitting"]
CITIES = ["Paris", "Tokyo", "Lagos", "Chicago", "Sydney", "Toronto"]
ANIMALS = ["cats", "dogs", "penguins", "ducks"]

GOOD_T = [
    "Why does {ing} need {act} at {t} degrees for {m} minutes?",
    "How many minutes of {act} does {ing} need in a {dish}, and why?",
    "Why do you add {ing2} to the {dish} after {act} the {ing}, and how much do you use?",
    "What's the best way to keep {ing} from {bad} while {act} it at {t} degrees, and why?",
    "How much {ing2} should I use for {s} servings of {dish}, and why does the amount matter?",
    "I {act} {ing} for {m} minutes in a {dish}, why does it still come out {bad}?",
]
MED_T = [
    "How do you make {dish} taste better?",
    "What's the trick to {act} {ing} properly?",
    "What do you usually put with {ing} in a {dish}?",
    "I love {dish}, so what goes well with {ing}?",
    "Do you prefer {ing} in a {dish} or on its own?",
    "What's your go-to {dish} recipe?",
]
ANSWER_T = [
    "I once burned {ing} while {act} it for {m} minutes, and the smoke alarm went off.",
    "My favorite is a {dish} with {ing} and a little {ing2}.",
    "Honestly, my best one is {dish}, made with {ing2} and {ing}.",
    "I usually cook {ing} for dinner, nothing fancy.",
]
VAGUE_T = [
    "I like {ing}.", "{dish}, I think.", "Pasta, mostly.", "Eggs, probably.", "I cook sometimes.",
    "Rice, I guess.", "Burned rice once.", "Toast.", "Soup, I think.",
]
OFF_T = [
    "What's the weather like in {city} today?",
    "Who won the game last night?",
    "Tell me a joke about {animal}.",
    "What's your favorite movie of all time?",
    "How do I fix my laptop's wifi?",
    "What song should I listen to on the bus?",
    "Do you like video games or board games?",
    "My {animal} keeps knocking things off the shelf.",
]
COMPLETE_TEXTS = [
    "I made it, and it was surprisingly good.",
    "Done! It tasted fine.",
    "I tried it and it was okay.",
    "Finished it, no burns.",
]
PASS_TEXTS = ["pass", "skip", "idk", "no idea", "dunno", "next"]
HELP_TEXTS = ["how do i play?", "what is this", "rules?", "help", "how does this work", "what do i do"]
START_TEXTS = ["hi", "hello", "hey", "let's play", "start", "play", "ready", "yo"]
TRUTH_TEXTS = ["truth", "Truth", "truth pls", "truth.", "T", "i pick truth", "truth!", "Truth please"]
DARE_TEXTS = ["dare", "Dare", "dare me", "D", "i pick dare", "dare!", "Dare please"]

CATEGORY_WEIGHTS = {"good": 28, "answer": 12, "medium": 16, "vague": 12, "off": 14,
                    "complete": 5, "pass": 5, "help": 5}


def fill(rng, template):
    return template.format(
        dish=rng.choice(DISHES), act=rng.choice(ACTS), ing=rng.choice(INGS), ing2=rng.choice(INGS2),
        bad=rng.choice(BADS), t=rng.randrange(160, 231, 5), m=rng.randrange(5, 46, 5),
        s=rng.randrange(2, 7), city=rng.choice(CITIES), animal=rng.choice(ANIMALS),
    )


def player_text(rng, cat):
    if cat == "good":
        out = fill(rng, rng.choice(GOOD_T))
    elif cat == "answer":
        out = fill(rng, rng.choice(ANSWER_T))
    elif cat == "medium":
        out = fill(rng, rng.choice(MED_T))
    elif cat == "vague":
        out = fill(rng, rng.choice(VAGUE_T))
    elif cat == "off":
        out = fill(rng, rng.choice(OFF_T))
    elif cat == "complete":
        out = rng.choice(COMPLETE_TEXTS)
    elif cat == "pass":
        out = rng.choice(PASS_TEXTS)
    else:
        out = rng.choice(HELP_TEXTS)
    # light noise: sometimes lowercase the first letter or drop the final punctuation
    if rng.random() < 0.2:
        out = out[0].lower() + out[1:]
    if rng.random() < 0.15:
        out = out.rstrip(".?!")
    return out


def episode(rng):
    msgs = [{"role": "system", "content": SYSTEM},
            {"role": "user", "content": rng.choice(START_TEXTS)},
            {"role": "assistant", "content": START_REPLY}]
    cats = list(CATEGORY_WEIGHTS)
    weights = [CATEGORY_WEIGHTS[c] for c in cats]
    for _ in range(rng.choice([1, 2, 2, 3])):
        if rng.random() < 0.5:
            kind = "truth"
            user_choice = rng.choice(TRUTH_TEXTS)
            reply = f"TRUTH: {rng.choice(TRUTHS)}\nAnswer it, or ask me a cooking question and I'll score it."
        else:
            kind = "dare"
            user_choice = rng.choice(DARE_TEXTS)
            reply = f"DARE: {rng.choice(DARES)}\nDo it, then tell me how it went and I'll score that."
        msgs.append({"role": "user", "content": user_choice})
        msgs.append({"role": "assistant", "content": reply})

        cat = rng.choices(cats, weights)[0]
        text = player_text(rng, cat)
        if cat == "help":
            reply = HELP_REPLY
        else:
            score, why = score_text(text)
            reply = f"SCORE: {score}/10. {why}\nTruth or Dare?"
        msgs.append({"role": "user", "content": text})
        msgs.append({"role": "assistant", "content": reply})
    return msgs


def build(n, seed):
    rng = random.Random(seed)
    return [{"messages": episode(rng)} for _ in range(n)]


def write_jsonl(path, rows):
    with open(path, "w", encoding="utf-8") as f:
        for r in rows:
            f.write(json.dumps(r, ensure_ascii=False) + "\n")


if __name__ == "__main__":
    out = HERE / "data"
    out.mkdir(exist_ok=True)
    train = build(900, seed=1)
    test = build(100, seed=2)
    write_jsonl(out / "train.jsonl", train)
    write_jsonl(out / "test.jsonl", test)
    # quick stats
    from collections import Counter
    c = Counter()
    for r in train:
        for m in r["messages"]:
            mm = re.match(r"SCORE: (\d+)/10", m["content"])
            if mm:
                c[int(mm.group(1))] += 1
    print(f"train episodes={len(train)} test episodes={len(test)}")
    print("score distribution (train):", dict(sorted(c.items())))
