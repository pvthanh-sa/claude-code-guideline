# The Dual-Engine Framework

The method behind every guide this skill writes. Distilled from the Kubernetes guide ([`examples/kubernetes-study-guide.md`](examples/kubernetes-study-guide.md)), where it was designed and refined with the learner.

## 1. The problem it solves

Complex IT subjects (Kubernetes, AWS, networking) are **systems**: understanding them lives in the links between components, not in the components. A flashcards-first loop, organised by chapter, fails in five ways:

1. **It drills the wrong unit.** A card holds one fact; the system lives in the links (who triggers whom, what changes at each hop, what breaks downstream).
2. **The card format pulls towards definitions.** A topic prompt is only a hint to the generator, so cards drift back to "What is X?".
3. **It tests before there is a model to test.** Retrieval without a causal picture strengthens fragments.
4. **It is siloed by chapter, while failures cross chapters.** One symptom has causes in several chapters.
5. **The one tool that can ask "why?" and "what next?" (chat) is used last.**

## 2. Two engines, one source of truth

| | NotebookLM: the closed-world tutor | Gemini: the open-world mentor |
| --- | --- | --- |
| **Truth comes from** | The learner's uploaded docs, with citations | The same notebook (attached) **plus** web sources it cites with dates |
| **Answers** | How does **my** system work, and why did it behave that way? | How does **the world** do this, what is it like, and what changes at scale? |
| **Commands** | `TRACE`, `PREDICT`, `DIAGNOSE` (lab scale), `CHAOS`, `DEBRIEF` | `INCIDENT` (production scale), `CONTEXT`, `DESIGN`, `INTERVIEW` (depends on the goal), `VERIFY`, `DEBRIEF`; `ANALOGY` (optional); `REVIEW` (modules without a diagram) |
| **Other tools used** | Audio Deep Dive (Short: with the docs' diagram open in Learn; from the day's misses in Review, optional), Quiz, Flashcards, Notes; Data Table once | A Gem with instructions only, the notebook attached in each chat; Deep Research, rarely |

The full keep/skip decision for every feature is in §7.

**Routing rule:**
- If the answer should be in the docs, ask NotebookLM.
- If it needs anything outside them (an alternative design, production scale, a newer version, a cloud service, another domain), ask Gemini.

**The docs stay the single source of truth.** Open-world knowledge is folded back into them once the learner has seen its official source, then re-synced, so NotebookLM can test it too.

**Why each command sits where it does:**
- `TRACE`, `PREDICT` and lab-scale `DIAGNOSE` must match the learner's labs exactly → NotebookLM.
- `INCIDENT`, `CONTEXT`, `DESIGN` and `INTERVIEW` need knowledge beyond the docs → Gemini.
- Pictures come from the docs' verified diagrams, after the learner has drawn their own. AI-drawn visuals never replace them; `REVIEW` covers only modules whose docs have no diagram.

## 3. Four kinds of question

Every question, from either engine, connects at least two components and is one of:

| Type | The learner must explain |
| --- | --- |
| **Who decides?** | Which component acts, what state it reads or writes, what triggers it |
| **What is the path?** | Every hop, and what changes at each one (where it goes next, identity, state) |
| **What if it fails?** | What breaks, what keeps working, the blast radius, how to prove it |
| **Why this design?** | The named alternative, and what the choice costs |

Banned in both engines:
- definitions ("What is X?", "Define X");
- acronyms and default values;
- "list the …";
- "which command or flag …";
- anything answerable with one term or one sentence copied from the sources.

Each subject also has a **cross-cutting distinction** that most failure questions reduce to (§9).

## 4. The learner's workflow: tailored modules, then Review

Each module in the study guide is a **self-contained guide**, read from top to bottom:
1. **Goal:** only what the core steps practise.
2. **Model.**
3. **Why these steps.**
4. **Before you start:** the files to tick and the diagrams to open.
5. **Learn:** steps with their prompts inline.
6. **Review.**

The learner never scrolls elsewhere to know what to do or what to paste. The guide does not allocate the learner's time.

**Steps are chosen per module, not stamped onto every module.** Pick from this menu by asking what kind of thing the module is (a chain, a path, a comparison of designs, a set of feedback loops, an abstract mapping) and what the docs can support:

| Step | Where | Use it when | Principle |
| --- | --- | --- | --- |
| Sketch (2 min) | Paper | Always | Pretesting / generation |
| Listen (Deep Dive, Short) | NotebookLM Audio Overview | Always; with the docs' diagrams open if they exist | Dual coding; worked example |
| Redraw + compare | Paper | The docs have a verified diagram of the module's flow | Retrieval with immediate feedback |
| Draw + `REVIEW` | Paper, then Gemini | No verified diagram exists (and add one to the docs as a gap) | Feedback on the learner's own model |
| `TRACE` | NotebookLM | The module has a flow or sequence to follow (almost always) | Self-explanation |
| `PREDICT` (3 of 5) | NotebookLM | Always | Predict, observe, explain |
| `DIAGNOSE` | NotebookLM | Only where the docs describe the failure mechanisms well enough (grep) | Problem solving |
| `ANALOGY` | Gemini | The model is abstract, or the docs contain an analogy worth stress-testing | Analogical encoding |
| `CONTEXT` | Gemini | Current practice or the learner's work platform differs from the lab | Transfer; currency |
| `INCIDENT` | Gemini | Production-scale failures differ from what the lab can show | Transfer under realistic conditions |
| `DESIGN` | Gemini | The module's skill is a design trade-off the learner will face | Transfer to new designs |
| `INTERVIEW` | Gemini | Interview goal; otherwise optional | Retrieval under pressure |
| Save (`DEBRIEF`) | Both | At the end of each engine's part | Errors become retrieval cues |

**Rules for choosing:**
- **Gemini:** one or two core commands per module, chosen for what the docs cannot give; the others go under *Optional*.
- **Why these steps:** write 2–4 sentences saying why this set, including the usual steps left out and why.
- **Goal:** ask only for abilities that the core steps practise.

**Kubernetes example:**
- **Module 1, the control loop:** no `DIAGNOSE`, because the docs barely cover control-plane troubleshooting. Instead, `ANALOGY` stress-tests the learner's own "K8s Company" analogy, and `CONTEXT` maps the lab to managed EKS.
- **Module 2, service networking:** `DIAGNOSE` is used, because selectors, endpoints and readiness are well documented. Then `CONTEXT` (what stays the same on EKS) and `INCIDENT`. Lab 3 Overview is not ticked: it walks packets through NAT, tunnels and conntrack, below the learner's foundation depth, so the module has a *Black boxes* line.
- **Module 6, identity:** there is no diagram, so draw + `REVIEW`, plus `ANALOGY` for an abstract model.

**Review**, inside each module: the day after (sleep consolidates memory), about a week later, about a month later. Review by retrieval first; the one listening step comes last and covers only the day's misses:

| Step | Where | What | Principle |
| --- | --- | --- | --- |
| Redraw | Paper | Blank-page redraw, then compare with the diagram (or the corrected `REVIEW` drawing); each miss becomes a `Weak links` line | Delayed retrieval; delayed judgement is accurate |
| Quiz | NotebookLM Quiz (Hard) | A scenario quiz with the module's scope filled in; **Explain** on every wrong answer | Testing effect with feedback |
| Weak links | NotebookLM Flashcards | Cards from all lines. Right → add ✓; wrong → clear its ✓s; three ✓ (right in three different reviews) → delete the line | Successive relearning |
| Mix | NotebookLM `CHAOS` or Gemini `INCIDENT` without a topic | From the second module on, one mixed drill per review | Interleaving |
| Listen back (optional) | NotebookLM Audio Overview: Deep Dive, Short (Default for more than three lines) | After the other review steps. The focus prompt holds a one-minute pass over the module's chain, then all the `Weak links` lines: each asked as a what-if with "pause and answer", then explained as a refutation (the causal chain, the usual wrong belief and why it fails, one case that turns out differently). Listened to the same day, never just before the next review; the learner answers aloud at each question and says the whole chain aloud at the end. It earns no ✓ | Restudy after a test; refutation; elaborative interrogation |

**Why Listen back is not a summary episode.** Re-hearing the main ideas restudies what the learner already recalls, which adds nothing to retention (Karpicke & Roediger, 2008) and makes them feel surer than they are (Dunlosky & Rawson, 2012). Audio earns its place only as feedback after the tests: restudy after a test pays off more than restudy alone (Arnold & McDermott, 2013), and the episode explains a miss in a form the flashcard back cannot, by naming the wrong belief, refuting it and giving a contrasting case. The one-minute chain is there only so each weak link is heard at its place in the chain, not as a loose fact. The learner wanted to hear all their mistakes from Learn, so every `Weak links` line goes in; a line already answered right that day gains little, but costs only time. Listening in the days just before the next review would inflate that review, so its ✓ marks would measure the echo instead of memory.

At the one-month review, the checked facts in `For Gemini & docs` are folded into the docs (with the user's consent), then synced.

**Tips, not steps:** the guide lists these as optional one-liners:
- `sure:` / `guess:` (a wrong `sure:` answer is a *Confident error*, marked `!`);
- writing down the expected quiz score;
- `hint` / `reveal`;
- asking in the learner's language;
- Delete chat history at a new module.

**Why this shape:** practice testing and distributed practice are the highest-utility learning techniques; rereading, highlighting and summarising are the lowest (Dunlosky et al., 2013). Every step retrieves, explains or predicts; none only re-exposes the learner to the material.

## 5. Handover, reconcile, conflicts

**Handover card.** NotebookLM's `DEBRIEF` prints it in a code block. The learner fills in only *Model in one sentence* (a 30-second recall from memory, never copied; Gemini judges it in one line before running the step) and sends the card **together with the next step's prompt, in one message**, so Gemini runs that step instead of choosing its own topic:
```
HANDOVER from NotebookLM, SCOPE: Module <n>, <name and sections>
Model in one sentence: <own words>
Links I got wrong: <confident errors first>
Open question: <a question about this module, or none>
```

**Scope.** Each module's first NotebookLM message starts with `SCOPE: Module <n>, <name and sections>`, and the handover card carries the same scope to Gemini. Both instruction blocks keep every question inside that scope. A mechanism from another topic is named in one line as a black box and listed under *Later* in `DEBRIEF`, never questioned. Mixed drills (`CHAOS`, `INCIDENT` without a topic) name the modules learned so far.

**Two NotebookLM notes** carry knowledge between the engines:

| Note | Filled by | Goes to |
| --- | --- | --- |
| `Weak links` (`A -> B because C`; `!` = confident error; ✓ per correct review) | Both engines' `DEBRIEF`, and the redraw comparisons | Flashcards at every review |
| `For Gemini & docs` | NotebookLM's *Hand to Gemini* lines; Gemini's *Upgrades* (`fact [Current practice, page, date, link]`), at most two per module, kept only once the learner has opened the link and found the quoted sentence | Questions → Gemini `CONTEXT` / `INCIDENT`; facts → the docs at the one-month review (with the user's consent), then sync and re-upload of `CHANGED` files |

**Conflict rule:**
- About the learner's lab: the docs win, unless an official source proves them wrong; then fix the doc.
- About the world: a dated official source wins; blogs do not count.
- Unresolved: it goes to `For Gemini & docs`.

## 6. Guard rails

| Risk | Rule |
| --- | --- |
| NotebookLM reduces hallucination but does not remove it, and misreads ASCII diagrams | Check the citation behind anything surprising; the learner looks at the docs' diagrams directly |
| Gemini is confidently wrong about versions and limits | Label every claim; cite official docs with dates; `VERIFY` quotes the deciding sentence |
| A model rechecking its own claim is not verification | The learner opens the link and finds the quoted sentence before a fact enters `For Gemini & docs` |
| The engines drift into topics the learner has not studied yet, because a module's sources (a whole Theory file) cover more than the module | A `SCOPE:` line in the first message and a scope rule in both instruction blocks; other topics become one-line black boxes and a *Later* list; mixed drills list only the modules learned |
| The docs go deeper than the learner's goal (a packet-by-packet walk through NAT, tunnels and conntrack), and the engines follow them | The depth is set at intake and written into both instruction blocks as a DEPTH rule; each module ticks only sources at its depth and names its *Black boxes*; Quiz prompts ban implementation detail |
| Unchecked material enters the closed world: *Search the web* imports, *Chats from Gemini*, notes converted to sources | Never use *Search the web* in the study notebook; untick *Chats from Gemini* in every source picker, Studio dialogs included; never **Convert to source** a study note |
| AI-drawn visuals (Video, Infographic, Canvas) can contradict verified diagrams | The learner draws first, then compares with the docs' diagrams |
| Analogies mislead beginners | Mapping table, 2 breaks with the misconception each causes, and the learner finds a third |
| Switching engines costs attention | Switch only between steps, with the card `DEBRIEF` prints |
| The open world invites passive reading | Gemini asks before it tells; `CONTEXT` is the only explaining mode and ends with a question |
| AI-generated quizzes and cards drift to definitions | Scenario-only prompts; skip definition cards; flashcards only from `Weak links` lines |
| Without tracking, weak links pile up and are never retested | ✓ marks, and flashcards from all lines at every review (§4) |

## 7. Tool selection

Tools are chosen for the learner, not because they exist. Every feature of both apps is rated on four questions:

1. **Active:** does it make the learner retrieve, produce, explain or decide?
2. **Accurate:** is it grounded in the docs or checkable? Wrong pictures and claims are hard to unlearn.
3. **Unique:** does it serve a step that nothing else in the setup serves better?
4. **Cheap:** does it cost few minutes and clicks for a beginner?

**Ratings:** Core passes all four and is used every week. Optional has a specific trigger. Skip adds nothing here. Never works against the method.

| Engine | Feature | Rating | Trigger / reason |
| --- | --- | --- | --- |
| NotebookLM | Chat with Custom instructions, length Default | Core | The only tool that keeps asking "why?" and grades reasoning; *Shorter* cuts off `DEBRIEF` |
| NotebookLM | Citations | Core | The learner's check on the AI |
| NotebookLM | Audio Overview: Deep Dive, Short, with the docs' diagram open | Core | Worked example; narration with a diagram beats either alone |
| NotebookLM | Join | Optional | One hop confuses the learner |
| NotebookLM | Audio Overview for *Listen back* (Deep Dive, from all the `Weak links` lines) | Optional | After the review's tests; asks before it explains; eyes-free, so it uses the dead time of the same day |
| NotebookLM | Notes, Save to note | Core | `Weak links` is the only progress record |
| NotebookLM | Quiz + Explain | Core | Scenario retrieval at every review, with feedback. Question types: Short Answer, Multiple Select, Multiple Choice; not Fill in the Blank, which tests terms |
| NotebookLM | Flashcards + Explain | Core | Successive relearning of the `Weak links` lines at every review |
| NotebookLM | Delete chat history | Optional | Start of a new module, after `DEBRIEF` is saved |
| NotebookLM | Data Table | Optional, once | Failure matrix after the module covering most components; paper first |
| NotebookLM | Mobile app | Optional | Review flashcards on the go; no scores kept |
| NotebookLM | Mind Map | Skip | Topic tree without causal arrows; the docs' diagrams show the flow |
| NotebookLM | Audio Brief, Critique, Debate | Skip | Passive; `DESIGN` practises trade-offs actively |
| NotebookLM | Learning Guide preset | Skip | Replaced by the Custom instructions |
| NotebookLM | Reports, Slide Deck | Skip | For reading or presenting, not retrieval |
| NotebookLM | Video Overview, Infographic | Never | Passive; AI-drawn pictures can contradict verified diagrams |
| NotebookLM | Search the web for new sources (Fast / Deep Research) | Never in the study notebook | Imports unchecked pages into the closed world |
| Gemini | Gem (instructions, no default tool, the notebook as Knowledge; fallback **+** → NotebookLM per chat) | Core | One mentor persona, reusable across subjects; every chat in it has the notebook |
| Gemini | Deep Research | Optional | At most twice per course, for broad `CONTEXT` topics |
| Gemini | Photo upload (`REVIEW`) | Optional | Modules whose docs have no diagram |
| Gemini | Canvas | Skip | An AI redraw competes with verified diagrams |
| Gemini | Guided Learning; quizzes and flashcards in chat | Skip | A second tutor without the method's rules; not grounded; no progress kept |
| Gemini | Gemini Live | Depends on the goal | Skip for "understand for work"; Optional for interviews (below) |
| Gemini | Scheduled actions | Skip | Cannot read `Weak links`; a repeating calendar event is enough |
| Gemini | Notebooks inside Gemini | Skip | Hidden memory and a third instruction set to maintain |

**Goal-dependent switches** (set at intake):
- **Depth.** *Foundation* for work and interviews: components, what each one does, reads and writes, and what users or operators see when it breaks; implementation details (for Kubernetes: packet rewriting, tunnels, IPs, ports, timers, library internals) are one-line black boxes. *Certification* (CKA and the like): implementation details are in scope when they explain a failure. The DEPTH rule in both instruction blocks carries it.
- **Understand for work** (the Kubernetes learner): foundation depth, and the table as is. `INTERVIEW` is optional, and its feedback is strengths, gaps and what to study next.
- **Interviews:** `INTERVIEW` in every module, with a hire / no-hire signal. Gemini Live is Optional for a spoken repeat; first ask it to list its commands, to confirm the Gem's rules loaded (not yet verified).
- **Certification:** add an exam-style quiz in Gemini (open-world, cited) next to NotebookLM's grounded quiz.

**Re-audit.** At SKILL.md step 8, list every current feature of both apps, not just the ones in use. Rate each new feature with the four questions and record the decision here, including Skip and Never. Never add a tool only because it is new.

## 8. Research basis

- **Which techniques work:** practice testing and distributed practice rate highest, rereading, highlighting and summarising lowest (Dunlosky et al., 2013): the whole workflow.
- **Experts organise knowledge by causal principles; novices by surface features** (Chi, Feltovich & Glaser, 1981): the four question types.
- **You get better at what you retrieve** (testing effect: Roediger & Karpicke, 2006): retrieve causal chains, not definitions.
- **Guessing before learning primes it** (pretesting: Richland, Kornell & Kao, 2009): the sketch before the audio.
- **Narration plus a diagram beats either alone** (modality effect: Mousavi, Low & Sweller, 1995): the audio with the docs' diagram open.
- **Explaining each step to yourself builds understanding** (self-explanation effect: Chi et al., 1989): `TRACE`.
- **Worked examples first, problems after** (expertise reversal effect: Kalyuga et al., 2003): audio first, then `PREDICT` / `DIAGNOSE` / `INCIDENT`.
- **Predict, then observe, then explain** (White & Gunstone, 1992): `PREDICT`.
- **Comparing cases builds transferable ideas** (analogical encoding: Gentner, Loewenstein & Thompson, 2003): the lab against current practice.
- **Spaced, repeated retrieval makes memory last** (Cepeda et al., 2006; successive relearning: Rawson & Dunlosky, 2011); dropping an item after one correct recall hurts retention (Karpicke & Roediger, 2008): three reviews, and ✓ marks until three correct recalls.
- **Producing an answer beats recognising one** (short-answer vs multiple-choice tests with feedback: Kang, McDermott & Roediger, 2007): Short Answer first among the Quiz question types.
- **Restudy after a test pays off more than restudy alone** (test-potentiated learning: Arnold & McDermott, 2013), while **restudying what you already recall adds nothing** (Karpicke & Roediger, 2008): *Listen back* comes after the tests and covers only the `Weak links` lines.
- **A misconception is corrected best when it is named, refuted and replaced by a causal explanation** (refutation texts: Tippett, 2010; Lewandowsky et al., 2012): *Listen back* states the usual wrong belief, why it fails, and a case that turns out differently.
- **High-confidence errors are the ones corrected best** (hypercorrection: Butterfield & Metcalfe, 2001): `sure:` and *Confident errors*.
- **Smooth explanations make learners overconfident** (Dunlosky & Rawson, 2012); **delayed judgements are accurate** (Nelson & Dunlosky, 1991): predicted vs actual quiz scores, next week's blank redraw.
- **Sleep consolidates new memories** (Diekelmann & Born, 2010): the first review comes the day after.
- **Effortful learning lasts; easy feels good but fades** (desirable difficulties: Bjork, 1994): "It should feel hard".
- **Mixing topics teaches discrimination** (interleaving: Rohrer & Taylor, 2007): the mixed drill, limited to modules already learned.
- **Intrinsic load grows with the number of elements that must be held together** (element interactivity: Sweller, 2010): a foundation module keeps a component-level model and leaves implementation details as black boxes, to be learned once that model is stable.
- **New knowledge must attach to what is already known; questions about topics not yet learned overload working memory** (cognitive load theory: Sweller, 1988): the `SCOPE` rule.

## 9. Adapting to a new subject

Fill these for the subject before writing modules. The Kubernetes column is the reference; the AWS column is a starting point to refine with the learner's docs.

| Slot | Kubernetes (done) | AWS (starting point) |
| --- | --- | --- |
| System description (`{{SYSTEM_DESCRIPTION}}`) | a set of components that act on shared state and forward traffic | a set of regional and zonal services, each with a control plane and a data plane, connected by networks and authorised by IAM |
| Cross-cutting distinction | the control plane decides, the data plane carries traffic | control plane vs data plane, and static stability (what keeps working when a control plane is impaired); zonal vs regional blast radius |
| What changes at each hop (`{{WHAT_CHANGES}}`) | where it goes next, identity, state | address (NAT, load balancer), route table, security group / NACL decision, IAM principal and credentials |
| Typical `TRACE` events | `kubectl apply` → running Pod; browser → Pod → database | browser → Route 53 → ALB → target in a private subnet → RDS; an EC2 instance assuming a role and calling S3 |
| Lab evidence (`{{LAB_EVIDENCE}}`) | kubectl get/describe/logs/events, metrics, curl | AWS CLI describe calls, CloudWatch metrics and logs, CloudTrail events, VPC Flow Logs, Reachability Analyzer, IAM policy simulator |
| Production context (`{{PRODUCTION_CONTEXT}}`) | several Availability Zones, many nodes, real AWS controllers and limits | several accounts and Regions, Organizations and SCPs, quotas and throttling, multi-AZ failover |
| Official docs (`{{OFFICIAL_DOCS}}`) | kubernetes.io, docs.aws.amazon.com, the project's own docs | docs.aws.amazon.com, the AWS Well-Architected Framework, the Amazon Builders' Library |
| Analogy domains | a company, a restaurant, an airport, the postal system | a city (roads = routes, gates = security groups), an airport (IAM = passport and boarding pass), the postal system |
| Implementation details left as black boxes at foundation depth (`{{IMPLEMENTATION_DETAILS}}`) | packet rewriting (NAT, iptables or IPVS rules, conntrack), tunnels, IPs, ports, timers, library internals | packet-level behaviour of NAT gateways and load balancers, CIDR arithmetic, API retry and timeout values |
| Reference diagrams | Theory, Lab 3 Overview, the Lab 1 network doc (all modules except identity) | to find in the learner's docs at step 4; a module without one gets `REVIEW` and a `Gaps` line |

## 10. Engine facts

Verified 2026-11-07 and 2026-11-08 (UI details against the user's screenshots on 2026-11-08). Re-check with WebSearch when older than about 3 months.

**NotebookLM:**
- **Custom chat:** the **⋮** menu at the top right (next to **Share**) → **Configure Chat** → goal **Custom** takes instructions of up to **10,000 characters** (the dialog shows a `0 / 10000` counter). The dialog offers the goals *Default*, *Learning Guide* and *Custom*, and a response length of *Default*, *Longer* or *Shorter*. The same menu has *Customize notebook*, *Copy notebook*, *Analytics* and *Delete chat history*. The sliders icon in the chat box is **not** chat configuration: it opens app connectors (Google Drive, Connect an app).
- **Name:** the app's footer reads "Gemini Notebook"; third-party guides say NotebookLM was renamed in July 2026. The URL and the guides still say NotebookLM.
- **Gemini chats as sources:** Gemini conversations that use the notebook appear in the Sources panel as a **Chats from Gemini** group, and **Select all** ticks them too.
- **Search the web for new sources:** the box at the top of the Sources panel (**Web**, **Fast Research** or **Deep Research**) finds web pages and can import them, and a Deep Research report, as sources.
- **Notes:** each note has a **Convert to source** button (seen 2026-11-08) that turns it into a source. Study notes (`Weak links`, `For Gemini & docs`) must never be converted.
- **Chat history:** each notebook has one saved chat thread per person. **⋮** → **Delete chat history** clears all of it; single messages cannot be deleted. **Save to note** sits under each reply, and **Add note** at the bottom of the Studio panel.
- **Audio Overview:** formats Deep Dive, Brief, Critique and Debate; lengths Short, Default and Long. Interactive **Join** reportedly works for Deep Dive only, and in English.
- **Video Overview:** formats Explainer, Short and Cinematic, in AI-generated visual styles; generating one can take 30 minutes or more.
- **Reports:** Briefing, Study guide, Blog post and *Create your own*; FAQ and Timeline may have become custom-only.
- **Flashcards and Quiz:** topic box, difficulty, number, language, source picker, and **Explain** with citations. The topic box is a hint, not a hard rule. No scores or progress are kept.
- **Data Table:** a Studio output with a custom prompt; it exports to Google Sheets.
- **Mobile app:** Audio Overviews can be downloaded for offline listening inside the app; flashcards and quizzes work on the phone.
- **Studio dialogs, seen 2026-11-05 and 2026-11-08:**
  - *Customize Audio Overview*: Format, Choose language, Length, Sources, the box *What should the AI hosts focus on in this episode?*, and suggestion chips that append text to the box. The box's limit is unverified: a user reported 500 characters on 2025-04-21 (the 10,000-character upgrade was for chat), so a prompt that takes pasted lines keeps its fixed part under about 360 characters. Ask the learner whether the box shows a counter.
  - *Flashcards*: Number of Cards, Level of Difficulty, Include Images, Choose language, Sources, topic box and chips.
  - *Quiz* (seen 2026-11-16): Number of Questions (Fewer / Standard / More), Level of Difficulty, Include Images (Include / Text Only), Question Types (Multiple Choice, Multiple Select, Fill in the Blank, Short Answer; several can be ticked), Choose language, Sources, *What should the topic be?* and suggestion chips.
- **Sources:** an uploaded file is a static copy. A changed file must be removed and re-uploaded; the sync script reports which ones. The free tier allows 50 sources per notebook; Pro allows more.

**Gemini:**
- **Notebooks as sources:** a notebook is attached in a chat with **+** → **NotebookLM** (documented by Google; Workspace accounts need NotebookLM enabled by the admin). Since April 2026, notebooks also live inside Gemini and sync both ways.
- **Gems:** created on the web only, through the side panel → **Gems** (or **Explore Gems**) → **New Gem**, with Name, Instructions, a default tool (including Guided Learning, Canvas and Deep Research) and Knowledge files; usable on mobile afterwards. A NotebookLM notebook **can** be a Gem's Knowledge (confirmed on the user's Workspace account, 2026-11-13); every chat in the Gem then has it, so it is not attached per chat. **+** → NotebookLM per chat is the fallback when the option is missing.
- **Guided Learning:** a Socratic tutor mode that builds a study plan; Gemini can also make quizzes, flashcards and study guides in chat.
- **Gemini Live:** voice conversation, with camera and screen sharing on mobile. Whether it uses a Gem's instructions and an attached notebook is unconfirmed.
- **Scheduled actions:** recurring prompts (daily, weekly or monthly), up to 10 at a time, at fixed intervals; on paid plans.
- **Notebooks inside Gemini:** per-notebook instructions and a notebook memory.
- **Canvas** builds interactive diagrams and pages; **Deep Research** writes long, cited reports.

Sources:
- [NotebookLM custom chat, 10,000 characters (Android Authority)](https://www.androidauthority.com/notebooklm-chat-customization-upgrade-3622570/)
- [NotebookLM Audio Overview formats (9to5Google)](https://9to5google.com/2025/09/02/notebooklm-audio-overview-debate/)
- [A 500-character limit on the Audio Overview prompt (lawsen.substack.com, 2025-04-21)](https://lawsen.substack.com/p/notebooklm-podcasts-but-good)
- [NotebookLM flashcards and quizzes (9to5Google)](https://9to5google.com/2025/09/08/notebooklm-flashcards-quizzes/)
- [NotebookLM adds Deep Research and more source types (Google blog)](https://blog.google/technology/google-labs/notebooklm-deep-research-file-types/)
- [NotebookLM new report formats (Android Authority)](https://www.androidauthority.com/notebooklm-new-report-formats-3673677/)
- [NotebookLM Video Overview guide (Chrome Story, 07/2026)](https://chromestory.com/2026/07/notebooklm-video-overview/)
- [NotebookLM app flashcards and quizzes (9to5Google)](https://9to5google.com/2025/11/06/notebooklm-app-flashcards-quizzes/)
- [Data Tables in NotebookLM (Google blog)](https://blog.google/technology/google-labs/notebooklm-data-tables/)
- [Use chat in NotebookLM (Google support)](https://support.google.com/notebooklm/answer/16179559?hl=en)
- [NotebookLM in Gemini (Workspace Updates, 01/2026)](https://workspaceupdates.googleblog.com/2026/01/take-notebooks-further-notebooklm-gemini.html)
- [Notebooks in the Gemini app (9to5Google, 04/2026)](https://9to5google.com/2026/04/08/gemini-app-notebooks/)
- [Create a custom Gem in the Gemini app (Chrome Story, 07/2026)](https://chromestory.com/2026/07/create-gem-gemini-app/)
- [Gemini Gems guide (Zapier)](https://zapier.com/blog/gemini-gems/)
- [Guided Learning in Gemini (Google blog)](https://blog.google/products-and-platforms/products/gemini/guided-learning-google-gemini/)
- [How to use Gemini Live's camera and screen sharing (Android Central)](https://www.androidcentral.com/apps-software/ai/how-use-gemini-live-camera-screen-sharing)
- [Schedule actions in Gemini Apps (Google support)](https://support.google.com/gemini/answer/16316416?hl=en-GB)

## 11. Anti-patterns seen so far

- **Flashcard rounds per chapter** produced "What is X?" cards; replaced by this framework.
- **Adding tools one by one as the learner asks** (Audio, then Video, then Mind Map) instead of rating every feature up front; replaced by §7 and an independent second design to compare against.
- **`PREDICT` failures the docs never describe** make NotebookLM improvise. Grep first; move them to Gemini.
- **Prompts asserting version facts** ("X is GA since …") go stale and get repeated as truth. Name topics; let Gemini verify.
- **A model "verifying" its own claim.** Only the quoted sentence on the official page, seen by the learner, counts.
- **`Weak links` without a review rule** pile up and are never retested; review them all at every review, with ✓ marks.
- **A guide written as a method spec instead of a learner workflow.** At 830 lines, with sessions, minutes and theory, the learner felt overwhelmed: *"tôi chỉ quan tâm tôi cần dùng tool làm gì để học thôi"*. Each module is now a self-contained guide with only the steps it needs; setup and samples live in a separate file; theory lives here.
- **The same steps stamped onto every module** (always all seven), which is mechanical. Choose the steps per module from the §4 menu, and say why.
- **A global step table with the prompts elsewhere.** The learner scrolls up and down between them. Each module is a self-contained guide with its prompts inline.
- **Prompts parked in an appendix or another file.** The learner has to jump away in the middle of a step. Put every prompt at the step that uses it.
- **Allocating the learner's time unasked** (sessions, minutes, weekly plans). Say what to do and when to review; the learner plans their own time.
- **Chat steps with no stated end, and clickable suggested questions.** A learner in `TRACE` did not know whether to keep answering or move on to `PREDICT`. Say how each chat step ends. NotebookLM's suggested-question chips under a reply turn retrieval into explanation, so tell the learner to ignore them.
- **No scope.** The Theory file covers every topic, so in the control-loop module NotebookLM kept asking about networking (kube-proxy, iptables, conntrack) that the learner had not studied: *"lúc tôi học module 1 trên Notebooklm, nó cứ nhắc về network mà tôi ko hiểu gì hết… Biết là mở rộng tốt nhưng đừng để mở rộng sang phần khác"*. Every session now carries a `SCOPE` line, and both instruction blocks keep to it.
- **"Go one level deeper" without a boundary.** In the control-loop module Gemini went deeper from Pods into HPA and Karpenter (Module 5). The notebook in its Knowledge holds every topic, so "deeper" became "elsewhere". The rule now reads "deeper inside the same module", every question is checked against the scope, and the learner can send `out of scope` to pull it back.
- **A handover card sent on its own.** Gemini's rule 7 aims its first question at the card's open question, so it drifted to a topic from a later module (conntrack, during the control-loop module). Send the card and the step's prompt in one message, and keep the open question only if it belongs to the current module. Even then, a learner asked whether sending the card was a step of its own and where the `CONTEXT` prompt went. The *Save* step now says the card goes with the next step's prompt, and that step says "paste the card, paste this prompt under it, and send both as one message".
- **Describing a dialog from memory instead of from its screen.** The Quiz step named three settings while the dialog showed seven, including the new *Question Types*. Every step that uses a dialog names every field the screenshot shows.
- **Hedging a step for every case the engine might show.** *Listen back* first said: put today's misses and `!` lines first "in case the hosts do not get through them all", and keep only today's misses if the box stops you at a reported 500 characters. The learner: *"Tôi nghĩ chỉ cần paste weak links thôi, cần gì dài dòng vậy?"* Write the plain action ("paste all your `Weak links` lines"); keep unverified limits and fallbacks in *Engine facts*, and fix the step only if the learner hits the limit.
- **Depth set by the docs instead of the goal.** Module 2 sent the learner to Lab 3 Overview's packet-by-packet walk and asked for "every address change and the node where it happens". NotebookLM followed the docs, and five of six weak links were implementation details (DNAT on the sending node, Calico IPIP, a connection pool's DNAT timing, conntrack). The learner: *"weaklinks gần như cả 1 module, so với những gì tôi đọc thì nó quá sâu xa… Nhu cầu tôi chỉ hiểu và nắm kiến thức nền thôi"*. The depth is now set at intake, written into both instruction blocks, and checked per module.
- **Guessing where a button is.** UI steps come only from the user's screenshots or dated sources.
- **Uploading the study guide itself as a source** makes the AI quiz about the method. Keep it out of the notebook.
- **Asking the learner to recall IPs, ports or names from labs** is trivia. Scenarios may *show* them, but questions never ask for them.
