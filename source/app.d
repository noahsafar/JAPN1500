import std.stdio;
import std.file;
import std.process : environment;
import std.string : toStringz, fromStringz, toLower;
import std.conv : to;
import core.stdc.stdlib : free;
import bindbc.loader; // for LoadMsg
import bindbc.loader.sharedlib : errors; // loader errors
import bindbc.sdl;
import std.utf : toUTF32;
import std.math : sqrt, sin;
import sdl_ttf; // SDL_ttf bindings
// sdl_mixer not used for now; use macOS afplay fallback instead
import std.process : spawnProcess;

// Owners
enum OWNER_JAKE = 0;
enum OWNER_NOAH = 1;
enum OWNER_SLIME = 2;
enum OWNER_DRACKY = 3;
enum OWNER_DRAGON = 4;

// Event system
enum EventKind { Dialog, Jump, MoveTo, MoveBy, WaitForKey, WaitTime, Composite, SpawnSign, SpawnSprite, ChangeBackground, Teleport, FadeToBlack, FadeFromBlack, DespawnActor, DespawnSprite, ShowFloatingText, DespawnFloatingText, HideDialog, TransformFloatingText, ScaleSpirit, ShakeSpirit, PulseSparkle, PulseGlow, ShowStatBoxes, DespawnStatBoxes }

// Floating text displayed on screen for the ShowFloatingText event;
class FloatingText {
    string text;
    float x;
    float y;
    double duration;
    double elapsed;
    double phase; // used for pulsing effect
    SDL_Texture* tex;
    int w;
    int h;
    bool visible; // whether to render this floating text
    this(string t, float x_, float y_, double d) {
        text = t; x = x_; y = y_; duration = d; elapsed = 0.0; phase = cast(double) (cast(ubyte) ((x + y) % 255)) / 255.0 * 6.283185307179586; tex = null; w = 0; h = 0;
        visible = true;
    }
}

class Event {
    EventKind kind;
    int owner; // OWNER_JAKE / OWNER_NOAH
    string text; // for Dialog
    string spawnSprite; // for SpawnSign; path of sprite to spawn
    string textLeft; // for ShowStatBoxes
    string textRight;
    float targetX; // for MoveTo
    float targetY; // optional: for MoveTo vertical
    bool moveX; // whether the MoveTo should move X
    bool moveY; // whether the MoveTo should move Y
    float speed; // for MoveTo
    SDL_Keycode waitKey; // for WaitForKey
    Event[] children; // for Composite

    // runtime state
    size_t childIndex;
    bool started;
    bool finished;
    float startX;
    float startY;
    bool waitForJumpFinish;
    int followOwner; // if >=0, dynamic target taken from this owner's current position
    bool parallelChildren; // for Composite events: start children in parallel
    // wait time fields
    double waitDuration;
    double waitElapsed;
    // Generic custom fields for event-specific needs
    int customI;
    double customF;
    bool moveTargetGlow; // whether MoveBy/MoveTo targets glow rather than character
    float deltaX;
    float deltaY;
    // optional pointer for spawned floating text (used by ShowFloatingText)
    FloatingText spawnText;

    this(EventKind k) { kind = k; started = false; finished = false; childIndex = 0; moveX = false; moveY = false; startX = 0.0f; startY = 0.0f; targetX = 0.0f; targetY = 0.0f; waitForJumpFinish = false; followOwner = -1; parallelChildren = false; spawnText = null; customI = 0; customF = 0.0; deltaX = 0.0f; deltaY = 0.0f; moveTargetGlow = false; }
}


int main()
{
    writeln("Starting program");
    // Load SDL dynamic library
    LoadMsg loadRet = loadSDL();
    if (loadRet != LoadMsg.success) {
        writeln("Failed to load SDL shared library. Errors:");
        foreach (err; errors) {
            writeln(" - ", fromStringz(err.message));
        }
        return 1;
    }

    if (!SDL_Init(SDL_INIT_VIDEO | SDL_INIT_AUDIO)) {
        writeln("SDL_Init failed: ", fromStringz(SDL_GetError()));
        return 1;
    }
    scope (exit) SDL_Quit();

    const int SCREEN_W = 800;
    const int SCREEN_H = 600;
    // TTF support: try to enable at runtime; fallback to rectangle-only
    bool ttfAvailable = false;
    TTF_Font* ttfFont = null;

    // SDL3 CreateWindow signature is (title, width, height, flags) — pass default flags
    SDL_Window* window = SDL_CreateWindow("JAPN1500 - Small SDL game",
                                          SCREEN_W, SCREEN_H,
                                          cast(SDL_WindowFlags_) 0);
    if (window is null) {
        writeln("SDL_CreateWindow failed: ", fromStringz(SDL_GetError()));
        return 1;
    }
    scope (exit) SDL_DestroyWindow(window);

    // SDL_CreateRenderer takes a name argument in SDL3; use null for the default renderer
    SDL_Renderer* ren = SDL_CreateRenderer(window, null);
    if (ren is null) {
        writeln("SDL_CreateRenderer failed: ", fromStringz(SDL_GetError()));
        return 1;
    }
    scope (exit) SDL_DestroyRenderer(ren);
    // Try to load SDL_ttf and enable font-based rendering for dialogs if possible.
    LoadMsg ttfLoadRet = loadSDLTTF();
    writeln("loadSDLTTF returned: ", ttfLoadRet);
    if (ttfLoadRet == LoadMsg.success) {
        writeln("TTF library loaded successfully");
        if (TTF_Init()) {
            writeln("TTF_Init succeeded");
            // Candidate font paths to try (macOS common locations + assets)
            string home = environment["HOME"];
            string[] fontCandidates = [
                "assets/fonts/NotoSansJP-Regular.ttf",
                "/Library/Fonts/AppleGothic.ttf",
                "/Library/Fonts/Arial Unicode.ttf",
                "/Library/Fonts/Arial Unicode MS.ttf",
                "/System/Library/Fonts/ヒラギノ角ゴ ProN W3.otf",
                "/System/Library/Fonts/ヒラギノ角ゴシック W3.ttc",
                home ~ "/Library/Fonts/NotoSansJP-Regular.ttf",
                home ~ "/Library/Fonts/Noto Sans JP Regular.ttf",
            ];
            // Helper: try to open font and test by rendering a sample Japanese string
            TTF_Font* tryOpenAndCheck(string pathToFont, string sample) {
                TTF_Font* f = TTF_OpenFont(toStringz(pathToFont), 18);
                if (f is null) return null;
                SDL_Colour testCol; testCol.r = 255; testCol.g = 255; testCol.b = 255; testCol.a = 255;
                SDL_Surface* testSurf = TTF_RenderText_Blended_Wrapped(f, toStringz(sample), cast(size_t) sample.length, testCol, 1024);
                if (testSurf is null) {
                    TTF_CloseFont(f);
                    return null;
                }
                // accept even if fallback glyphs are present; at least surface created
                SDL_DestroySurface(testSurf);
                return f;
            }

            foreach (fp; fontCandidates) {
                writeln("Trying font: ", fp);
                if (!exists(fp)) { writeln("  -> file does not exist: ", fp); continue; }
                TTF_Font* f = TTF_OpenFont(toStringz(fp), 18);
                if (f !is null) {
                    writeln("Opened font: ", fp);
                    ttfFont = f;
                    ttfAvailable = true;
                    break;
                } else {
                    writeln("  -> TTF_OpenFont failed for ", fp, ": ", fromStringz(SDL_GetError()));
                }
            }
            if (!ttfAvailable) {
                // No font found, we'll fall back to rectangle-only dialog rendering
                // Optional: log a warning to the console
                writeln("TTF initialized but no usable font found; falling back to rectangle-only dialog.");
                // If still no font, scan common font directories
                string[] dirsToScan = [
                    "assets/fonts",
                    "/Library/Fonts",
                    "/System/Library/Fonts",
                    home ~ "/Library/Fonts",
                ];
                foreach (d; dirsToScan) {
                    if (!exists(d)) continue;
                    foreach (entry; dirEntries(d, SpanMode.shallow)) {
                        if (entry.name.length < 5) continue;
                        string name = entry.name;
                        string ext = toLower(name[name.length - 4 .. $]);
                        if (ext == ".ttf" || ext == ".ttc" || ext == ".otf") {
                            string p = d ~ "/" ~ name;
                            writeln("Scanning font: ", p);
                            TTF_Font* f2 = tryOpenAndCheck(p, "テスト");
                            if (f2 !is null) {
                                writeln("Opened font from scan: ", p);
                                ttfFont = f2;
                                ttfAvailable = true;
                                break;
                            }
                        }
                    }
                    if (ttfAvailable) break;
                }
            }
        } else {
            writeln("TTF_Init failed: ", fromStringz(SDL_GetError()));
        }
    } else {
        // SDL_ttf not available; keep fallback behavior
        writeln("SDL_ttf not loaded");
    }
    scope (exit) {
        if (ttfFont !is null) TTF_CloseFont(ttfFont);
        if (ttfAvailable) TTF_Quit();
    }


    // Dialogue visible state
    bool dialogVisible = false;
    // Dialogue WAV used for macOS fallback playback; declared early so nested functions may reference it
    string dialogueWavPath = "assets/sounds/dialogue.wav";
    // Use global `dialogueWavPath` declared earlier for checks
    string dialogText = "";
    int dialogSpeaker = -1;
    bool dialogWaitingForSpace = false;
    // Typewriter effect: reveal text one UTF-8 codepoint at a time.
    size_t dialogVisibleBytes = 0; // number of bytes currently revealed from dialogText
    double dialogRevealTimer = 0.0; // accumulates time for reveal interval
    enum double DIALOG_CHAR_INTERVAL = 0.03; // seconds per character

    // Scripted event system
    Event[] events;
    size_t nextEventIndex = 0;
    Event activeEvent = null;
    bool scriptActive = false; // when the script is executing an event

    // Background music paths
    string rpgWavPath = "assets/sounds/rpg_trimmed.wav";
    string caveWavPath = "assets/sounds/cave.wav";
    string battleWavPath = "assets/sounds/battle.wav";
    string bossWavPath = "assets/sounds/boss.wav";
    // Sound effect paths
    string mapWavPath = "assets/sounds/map.wav";
    string attackWavPath = "assets/sounds/attack.wav";
    string hitWavPath = "assets/sounds/hit.wav";
    string victoryWavPath = "assets/sounds/victory.wav";
    string levelupWavPath = "assets/sounds/levelup.wav";
    string itemWavPath = "assets/sounds/item.wav";
    string zoomWavPath = "assets/sounds/zoom.wav";
    // Background music state
    int bgMusicPid = -1; // PID of background music process, -1 if not playing
    bool bgMusicPlaying = false;
    string currentBgMusicPath = ""; // Track current music for looping

    void showDialog(int speaker, string text) {
        dialogVisible = true;
        dialogText = text;
        dialogSpeaker = speaker;
        // Reset typewriter state so it reveals from the start
        dialogWaitingForSpace = true;
        dialogVisibleBytes = 0;
        dialogRevealTimer = 0.0;
        writeln("showDialog: speaker=", speaker, " text=\"", text, "\"");
        // Play the FIRST SECOND of dialogue.wav for Noah or Jake voices using macOS afplay fallback
        if (speaker == OWNER_NOAH || speaker == OWNER_JAKE) {
            writeln("DEBUG: speaker is Noah or Jake, checking for dialogue.wav");
            if (exists(dialogueWavPath)) {
                writeln("DEBUG: dialogue.wav exists at ", dialogueWavPath, ", spawning afplay...");
                try {
                    import std.process : Config;
                    auto pid = spawnProcess(["afplay", "-t", "1", dialogueWavPath], std.stdio.stdin, std.stdio.stdout, std.stdio.stderr, null, Config.detached);
                    writeln("DEBUG: afplay spawned for dialog pid=", pid.processID);
                } catch (Exception e) {
                    writeln("ERROR: failed to spawn afplay for dialog: ", e.msg);
                }
            } else {
                writeln("DEBUG: dialogue.wav NOT found at ", dialogueWavPath);
            }
        }
    }

    void hideDialog() {
        dialogVisible = false;
        dialogText = "";
        dialogSpeaker = -1;
        dialogWaitingForSpace = false;
        // Reset typewriter state
        dialogVisibleBytes = 0;
        dialogRevealTimer = 0.0;
        writeln("hideDialog");
    }

    // Render bottom textbox (basic fallback implementation)
    void renderBottomTextBoxImpl(SDL_Renderer* ren, bool haveFont, int screenW, int screenH, string text) {
        float margin = 20.0f;
        float pad = 12.0f;
        float boxH = 120.0f;
        float bx = margin;
        float bw = cast(float) screenW - margin*2;
        float by = cast(float) screenH - boxH - margin;
        SDL_FRect br = { bx, by, bw, boxH };
        SDL_SetRenderDrawColor(ren, 48, 48, 48, 230);
        SDL_RenderFillRect(ren, &br);
        SDL_SetRenderDrawColor(ren, 180, 180, 180, 255);
        SDL_RenderRect(ren, &br);
        // Render the provided text with TTF if possible
    if (haveFont && ttfFont !is null && text.length > 0) {
            SDL_Colour col;
            col.r = 255; col.g = 255; col.b = 255; col.a = 255;
            int wrapLen = cast(int) (bw - pad*2);
            SDL_Surface* surf = TTF_RenderText_Blended_Wrapped(ttfFont, toStringz(text), cast(size_t) text.length, col, wrapLen);
            if (surf !is null) {
                // Create texture from surface
                SDL_Texture* tex = SDL_CreateTextureFromSurface(ren, surf);
                if (tex !is null) {
                    // Destination rect inside the textbox
                    SDL_FRect textRect = { bx + pad, by + pad, cast(float) surf.w, cast(float) surf.h };
                    SDL_RenderTexture(ren, tex, null, &textRect);
                    SDL_DestroyTexture(tex);
                }
                SDL_DestroySurface(surf);
            }
        } else if (!haveFont && text.length > 0) {
            // Draw a simple placeholder for each codepoint in the string so the user
            // can see some indication that the text is present when TTF isn't available.
            float charW = 12.0f;
            float charH = 18.0f;
            float x = bx + pad;
            float y = by + pad;
            float maxRight = bx + bw - pad;
            auto codepoints = toUTF32(text);
            foreach (dchar ch; codepoints) {
                if (x + charW > maxRight) { x = bx + pad; y += charH + 4.0f; }
                SDL_FRect cr = { x, y, charW, charH };
                // white placeholder
                SDL_SetRenderDrawColor(ren, 255, 255, 255, 255);
                SDL_RenderFillRect(ren, &cr);
                // dark border
                SDL_SetRenderDrawColor(ren, 48, 48, 48, 255);
                SDL_RenderRect(ren, &cr);
                x += charW + 4.0f;
            }
        }
    }

    // Helper to create events more easily
    Event makeDialogEvent(int speaker, string text) {
        Event e = new Event(EventKind.Dialog);
        e.owner = speaker;
        e.text = text;
        return e;
    }
    Event makeJumpEvent(int speaker, bool waitForFinish = false) {
        Event e = new Event(EventKind.Jump);
        e.owner = speaker;
        e.waitForJumpFinish = waitForFinish;
        return e;
    }
    Event makeMoveEvent(int speaker, float targetX, float speed) {
        Event e = new Event(EventKind.MoveTo);
        e.owner = speaker; e.targetX = targetX; e.speed = speed; e.moveX = true; e.moveY = false; return e;
    }
    Event makeMoveByEvent(int speaker, float deltaX, float speed) {
        Event e = new Event(EventKind.MoveBy);
        e.owner = speaker; e.deltaX = deltaX; e.speed = speed; e.moveX = true; e.moveY = false; return e;
    }
    Event makeMoveEventY(int speaker, float targetY, float speed) {
        Event e = new Event(EventKind.MoveTo);
        e.owner = speaker; e.targetY = targetY; e.speed = speed; e.moveX = false; e.moveY = true; return e;
    }
    Event makeMoveByEventY(int speaker, float deltaY, float speed) {
        Event e = new Event(EventKind.MoveBy);
        e.owner = speaker; e.deltaY = deltaY; e.speed = speed; e.moveX = false; e.moveY = true; return e;
    }
    Event makeMoveEventXY(int speaker, float targetX, float targetY, float speed) {
        Event e = new Event(EventKind.MoveTo);
        e.owner = speaker; e.targetX = targetX; e.targetY = targetY; e.speed = speed; e.moveX = true; e.moveY = true; return e;
    }
    Event makeMoveByEventXY(int speaker, float deltaX, float deltaY, float speed) {
        Event e = new Event(EventKind.MoveBy);
        e.owner = speaker; e.deltaX = deltaX; e.deltaY = deltaY; e.speed = speed; e.moveX = true; e.moveY = true; return e;
    }
    Event makeMoveEventToOwner(int speaker, int targetOwner, float speed) {
        Event e = new Event(EventKind.MoveTo);
        e.owner = speaker; e.speed = speed; e.moveX = true; e.moveY = false; e.followOwner = targetOwner; return e;
    }
    Event makeWaitForKeyEvent(SDL_Keycode key) {
        Event e = new Event(EventKind.WaitForKey); e.waitKey = key; return e;
    }
    Event makeWaitTimeEvent(double seconds) {
        Event e = new Event(EventKind.WaitTime);
        e.waitDuration = seconds;
        e.waitElapsed = 0.0;
        return e;
    }
    Event makeMoveByEventGlow(int speaker, float deltaX, float speed) {
        Event e = new Event(EventKind.MoveBy);
        e.owner = speaker; e.deltaX = deltaX; e.speed = speed; e.moveX = true; e.moveY = false; e.moveTargetGlow = true; return e;
    }
    Event makeMoveByEventYGlow(int speaker, float deltaY, float speed) {
        Event e = new Event(EventKind.MoveBy);
        e.owner = speaker; e.deltaY = deltaY; e.speed = speed; e.moveX = false; e.moveY = true; e.moveTargetGlow = true; return e;
    }
    Event makeMoveByEventXYGlow(int speaker, float deltaX, float deltaY, float speed) {
        Event e = new Event(EventKind.MoveBy);
        e.owner = speaker; e.deltaX = deltaX; e.deltaY = deltaY; e.speed = speed; e.moveX = true; e.moveY = true; e.moveTargetGlow = true; return e;
    }
    Event makeCompositeEvent(Event[] children) {
        Event e = new Event(EventKind.Composite); e.children = children; return e;
    }
    Event makeParallelCompositeEvent(Event[] children) {
        Event e = new Event(EventKind.Composite); e.children = children; e.parallelChildren = true; return e;
    }
    Event makeFadeEvent(double seconds) {
        Event e = new Event(EventKind.FadeToBlack);
        e.waitDuration = seconds;
        e.waitElapsed = 0.0;
        return e;
    }
    Event makeSpawnSignEvent() {
        Event e = new Event(EventKind.SpawnSign);
        e.spawnSprite = "assets/sprites/sign.bmp";
        return e;
    }
    Event makeSpawnSpriteEvent(string path) {
        Event e = new Event(EventKind.SpawnSprite);
        e.spawnSprite = path;
        return e;
    }
    Event makeSpawnGlowEvent(int owner) {
        Event e = new Event(EventKind.SpawnSprite);
        e.spawnSprite = "assets/sprites/glow.bmp";
        e.owner = owner;
        return e;
    }
    Event makeDespawnSpriteEvent(string path) {
        Event e = new Event(EventKind.DespawnSprite);
        e.spawnSprite = path;
        return e;
    }
    Event makeDespawnGlowEvent(int owner) {
        Event e = new Event(EventKind.DespawnSprite);
        e.spawnSprite = "assets/sprites/glow.bmp";
        e.owner = owner;
        return e;
    }
    Event makeDespawnActorEvent(int owner) {
        Event e = new Event(EventKind.DespawnActor);
        e.owner = owner;
        return e;
    }
    Event makeChangeBackgroundEvent(string path) {
        Event e = new Event(EventKind.ChangeBackground);
        e.spawnSprite = path; // reuse field to hold the path
        return e;
    }
    Event makeTeleportEvent(int owner, float targetX, float targetY) {
        Event e = new Event(EventKind.Teleport);
        e.owner = owner; e.targetX = targetX; e.targetY = targetY; e.moveX = true; e.moveY = true; return e;
    }
    Event makeFadeInEvent(double seconds) {
        Event e = new Event(EventKind.FadeFromBlack);
        e.waitDuration = seconds; e.waitElapsed = 0.0; return e;
    }
    Event makeShowFloatingTextEvent(string text, float x, float y, double seconds) {
        Event e = new Event(EventKind.ShowFloatingText);
        e.text = text;
        e.targetX = x;
        e.targetY = y;
        e.waitDuration = seconds;
        e.waitElapsed = 0.0;
        return e;
    }
    Event makeDespawnFloatingTextEvent(string text) {
        Event e = new Event(EventKind.DespawnFloatingText);
        e.text = text;
        return e;
    }
    Event makeHideDialogEvent() {
        Event e = new Event(EventKind.HideDialog);
        return e;
    }
    Event makeTransformFloatingTextEvent(string text, string spritePath) {
        Event e = new Event(EventKind.TransformFloatingText);
        e.text = text; // matching floating text string
        e.spawnSprite = spritePath; // final sprite to spawn when transformed
        e.customI = 12; // number of toggles before transform
        e.customF = 0.6; // initial blink interval (seconds)
        e.waitElapsed = 0.0;
        return e;
    }
    Event makeScaleSpiritEvent(double targetScale, double seconds) {
        Event e = new Event(EventKind.ScaleSpirit);
        e.targetX = cast(float) targetScale;
        e.waitDuration = seconds;
        e.waitElapsed = 0.0;
        return e;
    }
    Event makeShakeSpiritEvent(double seconds, int amplitude) {
        Event e = new Event(EventKind.ShakeSpirit);
        e.waitDuration = seconds;
        e.waitElapsed = 0.0;
        e.customI = amplitude; // amplitude in pixels
        return e;
    }

    // Generic shake event helper for a specific actor (e.g., DRAGON)
    Event makeShakeEvent(int owner, double seconds, int amplitude) {
        Event e = new Event(EventKind.ShakeSpirit);
        e.owner = owner;
        e.waitDuration = seconds;
        e.waitElapsed = 0.0;
        e.customI = amplitude;
        return e;
    }
    Event makePulseSparkleEvent(double seconds, double amplitude, double freq) {
        Event e = new Event(EventKind.PulseSparkle);
        e.waitDuration = seconds; // if 0 or negative -> persist until despawn
        e.waitElapsed = 0.0;
        e.customF = amplitude; // amplitude (scale delta)
        e.targetX = cast(float) freq; // frequency (Hz) stored in targetX
        return e;
    }
    Event makePulseGlowEvent(int owner, double seconds, double amplitude, double freq) {
        Event e = new Event(EventKind.PulseGlow);
        e.owner = owner;
        e.waitDuration = seconds; // if 0 or negative -> persist
        e.waitElapsed = 0.0;
        e.customF = amplitude; // amplitude
        e.targetX = cast(float) freq; // frequency
        return e;
    }
    Event makeShowStatBoxesEvent(string leftText, string rightText, double seconds) {
        Event e = new Event(EventKind.ShowStatBoxes);
        e.textLeft = leftText;
        e.textRight = rightText;
        e.waitDuration = seconds;
        e.waitElapsed = 0.0;
        return e;
    }
    Event makeDespawnStatBoxesEvent() {
        Event e = new Event(EventKind.DespawnStatBoxes);
        return e;
    }

    // Helper: determine number of bytes in the next UTF-8 codepoint starting at pos
    size_t utf8NextCharLen(string s, size_t pos) {
        if (pos >= s.length) return 0;
        ubyte b = cast(ubyte) s[pos];
        if ((b & 0x80) == 0) return 1;
        else if ((b & 0xE0) == 0xC0) return 2;
        else if ((b & 0xF0) == 0xE0) return 3;
        else if ((b & 0xF8) == 0xF0) return 4;
        else return 1; // fallback
    }

    // Start an event
    // (moved further below to avoid referencing variables before declaration)

    // finishActiveEvent moved below because it references runtime variables


    // Helper to load BMP and create a texture
    SDL_Texture* loadTexture(const(string) path)
    {
        // Debug: print path details to help diagnose SDL_LOADBMP issues
        writeln("DEBUG: loadTexture path=", path, " exists=", exists(path), " cwd=", getcwd());
        SDL_Surface* surf = SDL_LoadBMP(toStringz(path));
        if (surf is null) {
            writeln("SDL_LoadBMP failed for ", path, ": ", fromStringz(SDL_GetError()));
            return null;
        }
    scope (exit) SDL_DestroySurface(surf);
        SDL_Texture* tex = SDL_CreateTextureFromSurface(ren, surf);
        if (tex is null) {
            writeln("SDL_CreateTextureFromSurface failed for ", path, ": ", fromStringz(SDL_GetError()));
            return null;
        }
        return tex;
    }
    
    // Special loader for slime BMPs that fixes broken alpha channel by converting
    // any 32-bit surface to an RGBX surface (no alpha) before creating the texture.
    SDL_Texture* loadSlimeTexture(const(string) path)
    {
        SDL_Surface* surf = SDL_LoadBMP(toStringz(path));
        if (surf is null) {
            writeln("SDL_LoadBMP failed for ", path, ": ", fromStringz(SDL_GetError()));
            return null;
        }

        // Set black (RGB 0,0,0) as the transparent color key before creating texture
        // This makes the black background around the slime transparent
        SDL_SetSurfaceColorKey(surf, true, SDL_MapSurfaceRGB(surf, 0, 0, 0));
        
        // Use the surface directly (with color key set)
        SDL_Surface* useSurf = surf;
        SDL_Texture* tex = SDL_CreateTextureFromSurface(ren, useSurf);
        if (tex is null) {
            writeln("SDL_CreateTextureFromSurface failed for ", path, ": ", fromStringz(SDL_GetError()));
            SDL_DestroySurface(surf);
            return null;
        }

        // Enable blending so the color key transparency works
        SDL_SetTextureBlendMode(tex, SDL_BLENDMODE_BLEND);

        // Log texture properties for debugging (format, size)
        SDL_PropertiesID props = SDL_GetTextureProperties(tex);
        int tfmt = cast(int) SDL_GetNumberProperty(props, SDL_PROP_TEXTURE_FORMAT_NUMBER, 0);
        int tw = cast(int) SDL_GetNumberProperty(props, SDL_PROP_TEXTURE_WIDTH_NUMBER, 0);
        int th = cast(int) SDL_GetNumberProperty(props, SDL_PROP_TEXTURE_HEIGHT_NUMBER, 0);
        writeln(path, " -> texture format=", tfmt, " size=", tw, "x", th, " (color key: black=transparent)");

        SDL_DestroySurface(surf);
        return tex;
    }

    // Create a texture from a TTF-rendered string, returning its texture and dimensions
    SDL_Texture* createTextTexture(string text, out int w, out int h) {
        w = 0; h = 0;
        if (!ttfAvailable || ttfFont is null) return null;
        SDL_Colour col; col.r = 255; col.g = 255; col.b = 255; col.a = 255;
        // Create a surface for the text; small max width is fine since our strings are short
        SDL_Surface* surf = TTF_RenderText_Blended_Wrapped(ttfFont, toStringz(text), cast(size_t) text.length, col, 4096);
        if (surf is null) return null;
        w = surf.w; h = surf.h;
        SDL_Texture* tex = SDL_CreateTextureFromSurface(ren, surf);
        SDL_DestroySurface(surf);
        if (tex !is null) SDL_SetTextureBlendMode(tex, SDL_BLENDMODE_BLEND);
        return tex;
    }

    // Create a texture from a TTF-rendered string using a desired wrap width in pixels.
    SDL_Texture* createWrappedTextTexture(string text, int wrapPixels, out int w, out int h) {
        w = 0; h = 0;
        if (!ttfAvailable || ttfFont is null) return null;
        SDL_Colour col; col.r = 255; col.g = 255; col.b = 255; col.a = 255;
        if (wrapPixels <= 0) wrapPixels = 4096;
        SDL_Surface* surf = TTF_RenderText_Blended_Wrapped(ttfFont, toStringz(text), cast(size_t) text.length, col, cast(uint) wrapPixels);
        if (surf is null) return null;
        w = surf.w; h = surf.h;
        SDL_Texture* tex = SDL_CreateTextureFromSurface(ren, surf);
        SDL_DestroySurface(surf);
        if (tex !is null) SDL_SetTextureBlendMode(tex, SDL_BLENDMODE_BLEND);
        return tex;
    }

    // Floating text objects used by ShowFloatingText events
    FloatingText[] floatingTexts;

    // Stat box state
    bool statBoxesVisible = false;
    string statBoxLeftText = "";
    string statBoxRightText = "";
    SDL_Texture* statBoxLeftTex = null;
    int statBoxLeftW = 0;
    int statBoxLeftH = 0;
    SDL_Texture* statBoxRightTex = null;
    int statBoxRightW = 0;
    int statBoxRightH = 0;

    // Stat box layout constants used by both the renderer and the texture creator
    float statBoxMarginH = 20.0f;
    float statBoxBetween = 8.0f; // closer together than before
    float statBoxExtraShrink = 10.0f; // reduce width per box
    float statBoxPad = 12.0f; // padding inside each box
    float statBoxHeightFixed = 140.0f; // height for each stat box

    void removeStatBoxes() {
        statBoxesVisible = false;
        statBoxLeftText = "";
        statBoxRightText = "";
        if (statBoxLeftTex !is null) { SDL_DestroyTexture(statBoxLeftTex); statBoxLeftTex = null; statBoxLeftW = 0; statBoxLeftH = 0; }
        if (statBoxRightTex !is null) { SDL_DestroyTexture(statBoxRightTex); statBoxRightTex = null; statBoxRightW = 0; statBoxRightH = 0; }
    }

    void removeFloatingText(FloatingText ft) {
        if (ft is null) return;
        if (ft.tex !is null) SDL_DestroyTexture(ft.tex);
        // find and remove
        size_t idx = size_t.max;
        foreach (i, t; floatingTexts) {
            if (t is ft) { idx = i; break; }
        }
        if (idx != size_t.max) {
            // remove by slicing
            if (idx == 0) {
                floatingTexts = floatingTexts[1 .. $];
            } else if (idx == floatingTexts.length - 1) {
                floatingTexts.length = floatingTexts.length - 1;
            } else {
                floatingTexts = floatingTexts[0 .. idx] ~ floatingTexts[idx+1 .. $];
            }
        }
        // Clear any events referencing this floating text so they don't try to
        // remove it again (or access freed texture pointers).
        void clearSpawnTextPointersInEvent(Event ev) {
            if (ev is null) return;
            if (ev.spawnText is ft) ev.spawnText = null;
            foreach (child; ev.children) clearSpawnTextPointersInEvent(child);
        }
        foreach (ev; events) clearSpawnTextPointersInEvent(ev);
    }

    // Slime sprite variables: animated spritesheet with 17 frames
    SDL_Texture* slimeSpritesheet = null;
    bool slimeScriptedMoving = false;
    int slimeFrame = 0;
    ulong slimeLastFrameTime = 0;
    enum ulong SLIME_FRAME_DELAY = 100; // milliseconds between frames (faster animation)
    enum int SLIME_TOTAL_FRAMES = 17; // 17 frames in the spritesheet
    enum int SLIME_FRAME_WIDTH = 256;  // each frame is 256x256
    enum int SLIME_FRAME_HEIGHT = 256;
    enum int SLIME_COLS = 5; // 5 columns in spritesheet
    
    // Sign sprite
    SDL_Texture* signTex = null;
    bool signVisible = false;
    float signX = cast(float) SCREEN_W - 150.0f;
    float signY = 0.0f; // set later (will be between Noah and Jake or fixed)
    // Background swap (forest2)
    SDL_Texture* bgTex2 = null;
    SDL_Texture* bgCave1 = null;
    SDL_Texture* bgCave2 = null;
    SDL_Texture* curBgTex = null; // will point to bgTex or bgTex2 at runtime
    string curBgPath = ""; // current background path string for verification
    // Dracky sprite
    SDL_Texture* drackyTex = null;
    bool drackyVisible = false;
    float drackyX = cast(float) SCREEN_W + 100.0f;
    float drackyY = -100.0f;
    bool drackyScriptedMoving = false;
    double drackyFloatTimer = 0.0;
    
    // Screen fade overlay alpha (0..255)
    float screenFadeAlpha = 0.0f;

    // Helper to get texture size (declare before we begin loading assets so we can use these earlier)
    int texWidth(SDL_Texture* t)
    {
        SDL_PropertiesID props = SDL_GetTextureProperties(t);
        return cast(int) SDL_GetNumberProperty(props, SDL_PROP_TEXTURE_WIDTH_NUMBER, 0);
    }
    int texHeight(SDL_Texture* t)
    {
        SDL_PropertiesID props = SDL_GetTextureProperties(t);
        return cast(int) SDL_GetNumberProperty(props, SDL_PROP_TEXTURE_HEIGHT_NUMBER, 0);
    }

    // ...existing code...

    // Load assets
    SDL_Texture* bgTex = loadTexture("assets/backgrounds/forest.bmp");
    if (bgTex is null) { return 1; }
    scope (exit) SDL_DestroyTexture(bgTex);
    // Second background for the next scene
    bgTex2 = loadTexture("assets/backgrounds/forest2.bmp");
    if (bgTex2 is null) { writeln("WARNING: failed to load assets/backgrounds/forest2.bmp"); }
    scope (exit) SDL_DestroyTexture(bgTex2);
    // Cave background
    bgCave1 = loadTexture("assets/backgrounds/cave1.bmp");
    if (bgCave1 is null) { writeln("WARNING: failed to load assets/backgrounds/cave1.bmp"); }
    scope (exit) SDL_DestroyTexture(bgCave1);
    // Cave2 background (used later during dramatic transition)
    bgCave2 = loadTexture("assets/backgrounds/cave2.bmp");
    if (bgCave2 is null) { writeln("WARNING: failed to load assets/backgrounds/cave2.bmp"); }
    scope (exit) SDL_DestroyTexture(bgCave2);
    // Arena background (used for event 61)
    SDL_Texture* bgArena = null;
    bgArena = loadTexture("assets/backgrounds/arena.bmp");
    if (bgArena is null) { writeln("WARNING: failed to load assets/backgrounds/arena.bmp"); }
    scope (exit) SDL_DestroyTexture(bgArena);
    // current background pointer
    curBgTex = bgTex;
    curBgPath = "assets/backgrounds/forest.bmp";

    // Helper: map a requested background path to its loaded texture pointer
    SDL_Texture* textureForPath(string p)
    {
        // Recognize arena background as a supported texture lookup
        if (p.length >= 9 && p[$ - 9 .. $] == "arena.bmp") return bgArena;
        if (p.length >= 9 && p[$ - 9 .. $] == "cave1.bmp") return bgCave1;
        if (p.length >= 9 && p[$ - 9 .. $] == "cave2.bmp") return bgCave2;
        if (p.length >= 11 && p[$ - 11 .. $] == "forest2.bmp") return bgTex2;
        if (p.length >= 10 && p[$ - 10 .. $] == "forest.bmp") return bgTex;
        // Fallback: return bgTex when unknown
        return bgTex;
    }

    SDL_Texture* noahIdleTex = loadTexture("assets/sprites/noah_idle.bmp");
    if (noahIdleTex is null) { return 1; }
    scope (exit) SDL_DestroyTexture(noahIdleTex);

    SDL_Texture* jakeIdleTex = loadTexture("assets/sprites/jake_idle.bmp");
    if (jakeIdleTex is null) { return 1; }
    scope (exit) SDL_DestroyTexture(jakeIdleTex);

    // Walking textures
    SDL_Texture* noahWalkTex = loadTexture("assets/sprites/noah_walking.bmp");
    if (noahWalkTex is null) { return 1; }
    scope (exit) SDL_DestroyTexture(noahWalkTex);

    SDL_Texture* jakeWalkTex = loadTexture("assets/sprites/jake_walking.bmp");
    if (jakeWalkTex is null) { return 1; }
    scope (exit) SDL_DestroyTexture(jakeWalkTex);

    // Slime spritesheet - single texture with 17 frames
    slimeSpritesheet = loadSlimeTexture("assets/sprites/slimes.bmp");
    if (slimeSpritesheet is null) {
        writeln("ERROR: Failed to load slimes.bmp spritesheet");
        return 1;
    }
    scope (exit) SDL_DestroyTexture(slimeSpritesheet);
    writeln("Slime spritesheet loaded: 17 frames (5 cols x 4 rows, 256x256 per frame)");

    // sign sprite
    signTex = loadSlimeTexture("assets/sprites/sign.bmp");
    if (signTex is null) {
        writeln("WARNING: Failed to load sign.bmp (it will not be displayed)");
    }
    scope (exit) SDL_DestroyTexture(signTex);

    // Dracky texture
    drackyTex = loadSlimeTexture("assets/sprites/dracky.bmp");
    if (drackyTex is null) {
        writeln("WARNING: failed to load dracky.bmp (it will not be displayed)");
    }
    scope (exit) SDL_DestroyTexture(drackyTex);

    // Dragon texture (final boss sprite) - animatable spritesheet
    SDL_Texture* dragonTex = null;
    bool dragonVisible = false;
    bool dragonFacingLeft = false;
    float dragonX = 0.0f;
    float dragonY = 0.0f;
    int dragonFrame = 0;
    ulong dragonLastFrameTime = 0UL;
    enum ulong DRAGON_FRAME_DELAY = 120; // ms between frames
    enum int DRAGON_TOTAL_FRAMES = 7; // 7 frames in spritesheet
    enum int DRAGON_COLS = 5; // 5 columns
    enum int DRAGON_ROWS = 2; // 2 rows (second row only uses first 2 frames)
    bool dragonScriptedMoving = false;

    dragonTex = loadSlimeTexture("assets/sprites/dragon.bmp");
    if (dragonTex is null) {
        writeln("WARNING: failed to load assets/sprites/dragon.bmp (dragon won't appear)");
    }
    scope (exit) SDL_DestroyTexture(dragonTex);

    // Query texture sizes
    int bgW = texWidth(bgTex);
    int bgH = texHeight(bgTex);
    // If background doesn't fill screen, we'll scale it.

    int noahW = texWidth(noahIdleTex);
    int noahH = texHeight(noahIdleTex);
    int jakeW = texWidth(jakeIdleTex);
    int jakeH = texHeight(jakeIdleTex);

    // Use a fixed sprite height and compute widths from original aspect ratios
    enum float SPRITE_HEIGHT = 100.0f; // height in pixels (both sprites will match this)
    float noahHf = SPRITE_HEIGHT;
    float noahWf = (noahH != 0) ? cast(float) noahW * (noahHf / cast(float) noahH) : SPRITE_HEIGHT;
    float jakeHf = SPRITE_HEIGHT;
    float jakeWf = (jakeH != 0) ? cast(float) jakeW * (jakeHf / cast(float) jakeH) : SPRITE_HEIGHT;
    // (slime sprite variables declared earlier)

    // Spirit spritesheet (converted from floating text)
    SDL_Texture* spiritSpritesheet = null;
    bool spiritVisible = false;
    float spiritX = 0.0f;
    float spiritY = 0.0f;
    int spiritFrame = 0;
    ulong spiritLastFrameTime = 0;
    enum ulong SPIRIT_FRAME_DELAY = 80; // milliseconds between frames
    enum int SPIRIT_TOTAL_FRAMES = 120;
    enum int SPIRIT_COLS = 5;
    enum int SPIRIT_ROWS = 24;

    // Spirit rendering scale
    float spiritScale = 1.0f;

    // Sparkle sprite variables
    SDL_Texture* sparkleTex = null;
    bool sparkleVisible = false;
    float sparkleX = 0.0f;
    float sparkleY = 0.0f;
    float sparkleScale = 1.0f;
    // Base scale for sparkle; pulse oscillates around this base to avoid drift
    float sparkleBaseScale = 1.0f;
    // Pulse state for sparkle
    bool sparklePulseActive = false;
    double sparklePulseAmp = 0.0;
    double sparklePulseFreq = 0.0;
    double sparklePulseTimer = 0.0;
    // Glow sprite variables for Noah/Jake - uses separate instances per actor
    SDL_Texture* glowTex = null;
    bool noahGlowVisible = false;
    float noahGlowX = 0.0f;
    float noahGlowY = 0.0f;
    float noahGlowScale = 1.0f;
    float noahGlowBaseScale = 1.0f;
    bool noahGlowPulseActive = false;
    double noahGlowPulseAmp = 0.0;
    double noahGlowPulseFreq = 0.0;
    double noahGlowPulseTimer = 0.0;

    bool jakeGlowVisible = false;
    float jakeGlowX = 0.0f;
    float jakeGlowY = 0.0f;
    float jakeGlowScale = 1.0f;
    float jakeGlowBaseScale = 1.0f;
    bool jakeGlowPulseActive = false;
    double jakeGlowPulseAmp = 0.0;
    double jakeGlowPulseFreq = 0.0;
    double jakeGlowPulseTimer = 0.0;

    // Audio: dialogue clip path for macOS playback fallback
    // `dialogueWavPath` previously declared at file-level; use that global variable.

    // Load spirit spritesheet texture
    spiritSpritesheet = loadSlimeTexture("assets/sprites/spirit.bmp");
    if (spiritSpritesheet is null) {
        writeln("WARNING: failed to load assets/sprites/spirit.bmp (spirit animation will not appear)");
    }
    scope (exit) SDL_DestroyTexture(spiritSpritesheet);

    // Sparkle sprite
    sparkleTex = loadSlimeTexture("assets/sprites/sparkle.bmp");
    if (sparkleTex is null) {
        writeln("WARNING: failed to load assets/sprites/sparkle.bmp (sparkle animation will not appear)");
    }
    scope (exit) SDL_DestroyTexture(sparkleTex);
    // Path to dialogue WAV and try to load it via SDL_mixer for short playback
    if (!exists(dialogueWavPath)) {
        writeln("WARNING: dialogue.wav not found at: ", dialogueWavPath);
    }

    // Glow sprite texture used for transforms (Noah/Jake)
    glowTex = loadSlimeTexture("assets/sprites/glow.bmp");
    if (glowTex is null) {
        writeln("WARNING: failed to load assets/sprites/glow.bmp (glow transforms won't appear)");
    }
    scope (exit) SDL_DestroyTexture(glowTex);

    // Initial positions (left side): Noah above Jake, both at the same X and
    // positioned further down the screen (with a bottom margin).
    float leftMargin = 50.0f;
    float verticalGap = 40.0f; // space between Noah and Jake (Noah sits higher)
    float noahX = leftMargin;
    // Position both sprites up on the screen so Noah is above Jake (Noah higher)
    float noahY = 260.0f; // lowered further to move them down a bit more
    float jakeX = leftMargin; // same X as Noah
    float jakeY = noahY + noahHf + verticalGap;

    // Actors visibility (allow hiding/despawning)
    bool noahVisible = true;
    bool jakeVisible = true;

    // Movement flags
    bool nLeft, nRight, nUp, nDown; // Noah
    bool jLeft, jRight, jUp, jDown; // Jake
    // Scripted movement flags (true while a scripted MoveTo for the character is running)
    bool noahScriptedMoving = false;
    bool jakeScriptedMoving = false;

    enum float SPEED = 200.0f; // pixels per second

    // Animation settings: alternate between normal and mirrored walking frame
    enum double ANIM_INTERVAL = 0.15; // seconds between toggles
    double noahAnimTimer = 0.0;
    bool noahFacingLeft = false; // which way Noah is facing
    bool noahWalkPhase = false;  // walking frame phase (mirror toggle)
    double jakeAnimTimer = 0.0;
    bool jakeFacingLeft = false; // whether Jake is facing left
    bool jakeWalkPhase = false;  // walking frame phase: toggles to animate mirrored frame

    // Quick jump settings (no walking texture animation when jumping)
    enum float JUMP_HEIGHT = 20.0f; // pixels to move up during the jump
    enum double JUMP_DURATION = 0.2; // seconds total (up + down)
    double noahJumpTimer = 0.0;
    bool noahJumping = false;
    float noahJumpOffset = 0.0f;
    double jakeJumpTimer = 0.0;
    bool jakeJumping = false;
    float jakeJumpOffset = 0.0f;

    // Scripted events: set up a sequence of events that run when SPACE is pressed
    float jakeOrigX = jakeX;
    float noahOrigX = noahX;
    float jakeOrigY = jakeY;
    float noahOrigY = noahY;
    // Slime position/animation state
    float slimeX = cast(float) SCREEN_W + 20.0f; // spawn just off-screen to the right
    // Place slime vertically between Noah and Jake's centers, offset so slime is centered
    float slimeY = ((noahY + (noahHf * 0.5f)) + (jakeY + (jakeHf * 0.5f))) * 0.5f - (64.0f / 2.0f);
    writeln("Slime initial position: X=", slimeX, " Y=", slimeY, " (screen width=", SCREEN_W, ")");
    // Debug autoplay test: if DEBUG_AUTOPLAY_DIALOGUE env var set, attempt to play the dialogue WAV at program start
    string dAuto = "";
    try { dAuto = environment["DEBUG_AUTOPLAY_DIALOGUE"]; } catch (Exception) {}
    if (dAuto.length > 0) {
        writeln("DEBUG: Attempting to auto-play dialogue.wav via afplay ...");
        try {
            if (exists(dialogueWavPath)) {
                auto p = spawnProcess(["afplay", "-t", "1", dialogueWavPath]);
                writeln("DEBUG: spawnProcess returned PID (or object): ", p); // logs the Process instance
            } else {
                writeln("DEBUG: dialogue.wav doesn't exist: ", dialogueWavPath);
            }
        } catch (Exception e) {
            writeln("DEBUG: spawnProcess failed: ", e.msg);
        }
    }
    // set signY to be mid between Noah and Jake
    signY = ((noahY + (noahHf * 0.5f)) + (jakeY + (jakeHf * 0.5f))) * 0.5f - (64.0f / 2.0f);

    // Create events sequence
    // Enter scene Y for event 21 (lower and level the characters)
    // Move them further down (closer to the bottom of the screen)
    float enterY = cast(float) SCREEN_H - 130.0f; // was -150.0f; moved a tiny bit further down towards the bottom
    // Cave entrance should be just a little higher than the forest entrance
    float caveEnterY = enterY - 160.0f; // 160px higher on screen (actors appear even higher)
    // 0) Event 0: Start background music on first SPACE press
    events ~= makeWaitTimeEvent(0.0); // Instantly completes, but music starts in startEvent
    // 1) Jake jump -> wait 0.2s -> dialog
    events ~= makeCompositeEvent([ makeJumpEvent(OWNER_JAKE), makeWaitTimeEvent(0.2), makeDialogEvent(OWNER_JAKE, "ジェイク: …いたたた…えっ？ここどこ？ここはラブじゃないよね？") ]);
    // 2) Noah jump + dialog
    events ~= makeCompositeEvent([ makeJumpEvent(OWNER_NOAH), makeDialogEvent(OWNER_NOAH, "ノア: 何だこれ...森？ゆめ？眠ってしまったかな…ジェイク、つねって！") ]);
    // 3) Jake walks up to Noah, wait for N press (Noah jump), Jake comes back
    float jakeNearNoahX = jakeX; // stay at current X, move vertically to Noah's area
    float jakeNearNoahY = noahY + noahHf + 6.0f; // target Y to be near Noah (slightly below Noah)
    events ~= makeCompositeEvent([ makeMoveEventXY(OWNER_JAKE, jakeNearNoahX, jakeNearNoahY, 120.0f), makeWaitForKeyEvent(SDLK_SPACE), makeJumpEvent(OWNER_NOAH, true), makeMoveEventXY(OWNER_JAKE, jakeOrigX, jakeOrigY, 120.0f) ]);
    // 4) Noah '...' dialog
    events ~= makeDialogEvent(-1, "…");
    // 4b) (moved) Noah jump then speaks: "そうだね。あそこ見て！" - now moved to be event 7
    // 5) Jake goes to the middle of the screen then returns
    float jakeMiddleX = cast(float) SCREEN_W / 2.0f - (jakeWf / 2.0f);
    events ~= makeCompositeEvent([ makeMoveEvent(OWNER_JAKE, jakeMiddleX, 160.0f), makeMoveEvent(OWNER_JAKE, jakeOrigX, 160.0f) ]);
    // 6) Jake jump + final dialog
    events ~= makeCompositeEvent([ makeJumpEvent(OWNER_JAKE), makeDialogEvent(OWNER_JAKE, "ジェイク: ね、これって僕たちが作った魔法の森みたいだ。") ]);
    // 7) Noah jump then speaks: "そうだね。あそこ見て！"
    events ~= makeCompositeEvent([ makeJumpEvent(OWNER_NOAH, true), makeDialogEvent(OWNER_NOAH, "ノア: そうだね。あそこ見て！") ]);
    // 8) Slime walks in from right and stops in the middle of the screen
    float slimeTargetX = cast(float) SCREEN_W * 0.75f; // stop 1/4 into the screen from the right
    writeln("Event 8 setup: Slime will move from X=", slimeX, " to targetX=", slimeTargetX, " (screen width=", SCREEN_W, ")");
    events ~= makeCompositeEvent([ makeMoveEvent(OWNER_SLIME, slimeTargetX, 80.0f) ]);

    // 9) Noah jumps and comments
    events ~= makeCompositeEvent([ makeJumpEvent(OWNER_NOAH, true), makeDialogEvent(OWNER_NOAH, "ノア: 俺たちが作った化け物に似ているな。") ]);
    
    // 10) Slime exits to the right of the screen while animating
    float slimeExitX = cast(float) SCREEN_W + 200.0f; // move off-screen
    events ~= makeCompositeEvent([ makeMoveEvent(OWNER_SLIME, slimeExitX, 160.0f) ]);

    // 11) Jake jumps and reacts
    events ~= makeCompositeEvent([ makeJumpEvent(OWNER_JAKE, true), makeDialogEvent(OWNER_JAKE, "ジェイク: まさか…ノア、ゲームの中に入ったのか？") ]);

    // 12) Noah jumps and points out the sign/map
    events ~= makeCompositeEvent([ makeJumpEvent(OWNER_NOAH, true), makeDialogEvent(OWNER_NOAH, "ノア: ね、あのサイン見て！この世界の地図じゃないか？") ]);
    // 13) Show sign on the right side of the screen
    events ~= makeCompositeEvent([ makeSpawnSignEvent() ]);

    // 14) Jake walks to sign
    float jakeToSignX = signX - 80.0f; // stand a bit left of the sign
    events ~= makeCompositeEvent([ makeMoveEvent(OWNER_JAKE, jakeToSignX, 120.0f) ]);

    // 15) Jake jumps and dialog
    events ~= makeCompositeEvent([ makeJumpEvent(OWNER_JAKE, true), makeDialogEvent(OWNER_JAKE, "ジェイク: 僕たちはここだ。地図によると、この道を進むと出口が見つかるかも。") ]);

    // 16) Noah walks to Jake (dynamic target to Jake's current position)
    events ~= makeCompositeEvent([ makeMoveEventToOwner(OWNER_NOAH, OWNER_JAKE, 120.0f) ]);

    // 17) Noah jumps and dialog
    events ~= makeCompositeEvent([ makeJumpEvent(OWNER_NOAH, true), makeDialogEvent(OWNER_NOAH, "ノア: そうだね。二つの地方を通らなくちゃいけないと思う。けど、一緒にきょうりょくすれば、無敵だ。") ]);

    // 18) Jake jumps and dialog
    events ~= makeCompositeEvent([ makeJumpEvent(OWNER_JAKE, true), makeDialogEvent(OWNER_JAKE, "ジェイク: たしかに！行こう！") ]);

    // 19) Noah and Jake walk to the right out of the screen (parallel)
    float groupExitX = cast(float) SCREEN_W + 200.0f;
    float groupLeftExitX = -200.0f; // left off-screen exit for mirrored behaviors
    events ~= makeParallelCompositeEvent([ makeMoveEvent(OWNER_JAKE, groupExitX, 160.0f), makeMoveEvent(OWNER_NOAH, groupExitX, 160.0f) ]);

    // 20) Fade to black over 2 seconds
    events ~= makeCompositeEvent([ makeFadeEvent(2.0) ]);

    // 21) Fade from black to reveal forest2 and Noah/Jake walk in from left and walk around
    events ~= makeCompositeEvent([
        makeChangeBackgroundEvent("assets/backgrounds/forest2.bmp"),
        makeDespawnSpriteEvent("assets/sprites/sign.bmp"),
        // Place both Noah and Jake off-left and lower (same Y level)
        makeTeleportEvent(OWNER_NOAH, -200.0f, enterY),
        makeTeleportEvent(OWNER_JAKE, -200.0f, enterY),
        makeFadeInEvent(2.0),
        // Come in: Noah first, Jake follows with a slight delay
        makeParallelCompositeEvent([
            makeMoveEvent(OWNER_NOAH, 150.0f, 120.0f),
            makeCompositeEvent([ makeWaitTimeEvent(0.35), makeMoveEvent(OWNER_JAKE, 230.0f, 120.0f) ])
        ]),
        makeWaitTimeEvent(1.5),
        // Walk-around pattern: left/right for a few seconds with non-equal timings
        makeParallelCompositeEvent([
            makeCompositeEvent([
                makeMoveEvent(OWNER_NOAH, 120.0f, 80.0f), makeWaitTimeEvent(0.5),
                makeMoveEvent(OWNER_NOAH, 160.0f, 80.0f), makeWaitTimeEvent(0.3),
                makeMoveEvent(OWNER_NOAH, 140.0f, 80.0f)
            ]),
            makeCompositeEvent([
                makeWaitTimeEvent(0.25), makeMoveEvent(OWNER_JAKE, 210.0f, 90.0f), makeWaitTimeEvent(0.35),
                makeMoveEvent(OWNER_JAKE, 200.0f, 90.0f), makeWaitTimeEvent(0.55), makeMoveEvent(OWNER_JAKE, 220.0f, 90.0f)
            ])
        ]),
        makeWaitTimeEvent(1.0)
    ]);

    // 22) Jake jumps and comments
    events ~= makeCompositeEvent([ makeJumpEvent(OWNER_JAKE, true), makeDialogEvent(OWNER_JAKE, "ジェイク：ね、ノア。作ったこのグラフィック、本当にきれいだね。") ]);

    // 23) Noah jumps and replies
    events ~= makeCompositeEvent([ makeJumpEvent(OWNER_NOAH, true), makeDialogEvent(OWNER_NOAH, "ノア：ありがとう。") ]);

    // 24) Dracky comes in from top-right, floats, then leaves
    events ~= makeCompositeEvent([
        makeSpawnSpriteEvent("assets/sprites/dracky.bmp"),
        makeMoveEventXY(OWNER_DRACKY, cast(float) SCREEN_W - 120.0f, 40.0f, 80.0f),
        makeWaitTimeEvent(2.0),
        makeMoveEventXY(OWNER_DRACKY, cast(float) SCREEN_W + 200.0f, -120.0f, 160.0f),
        makeDespawnSpriteEvent("assets/sprites/dracky.bmp")
    ]);

    // 25) Noah jumps and speaks
    events ~= makeCompositeEvent([ makeJumpEvent(OWNER_NOAH, true), makeDialogEvent(OWNER_NOAH, "ノア: でも、見たことのないバグもあるね。  この冒険は、僕たちが作ったものをもっとよく知るチャンスかもしれない。") ]);

    // 26) Jake jumps and replies
    events ~= makeCompositeEvent([ makeJumpEvent(OWNER_JAKE, true), makeDialogEvent(OWNER_JAKE, "ジェイク：そうか。言われてみれば、そうだね。") ]);

    // 27) Noah jumps and points toward a cave
    events ~= makeCompositeEvent([ makeJumpEvent(OWNER_NOAH, true), makeDialogEvent(OWNER_NOAH, "ノア：あ~、あのどうくつ見える？きおくがただしければ、あの中に、宝物があるはずだよ。でも気をつけて。変な音がする…") ]);

    // 28) Noah & Jake walk to almost the right edge, then disappear one after another
    // Move the 'stop and despawn' X slightly left to despawn earlier
    float almostEndXNoah = cast(float) SCREEN_W - 190.0f; // moved a bit further left to despawn earlier
    float almostEndXJake = cast(float) SCREEN_W - 160.0f; // moved a bit further left to despawn earlier
    events ~= makeCompositeEvent([
        // Walk both near the right edge simultaneously, but despawn each when
        // they individually reach the target X (Noah first, Jake slightly later)
        makeParallelCompositeEvent([
            makeCompositeEvent([ makeMoveEvent(OWNER_NOAH, almostEndXNoah, 120.0f), makeDespawnActorEvent(OWNER_NOAH) ]),
            makeCompositeEvent([ makeMoveEvent(OWNER_JAKE, almostEndXJake, 120.0f), makeWaitTimeEvent(0.25), makeDespawnActorEvent(OWNER_JAKE) ])
        ])
    ]);

    // 29) Fade to black (same as event 20)
    events ~= makeCompositeEvent([ makeFadeEvent(2.0) ]);

    // 30) Fade from black to reveal cave1 and Noah/Jake walk in from left
    events ~= makeCompositeEvent([
        makeChangeBackgroundEvent("assets/backgrounds/cave1.bmp"),
        makeDespawnSpriteEvent("assets/sprites/sign.bmp"),
    // ensure they are visible by teleporting them off the left again
    makeTeleportEvent(OWNER_NOAH, -200.0f, caveEnterY),
    makeTeleportEvent(OWNER_JAKE, -200.0f, caveEnterY),
        makeFadeInEvent(2.0),
    // Show floating text immediately after fade-in so it is already visible when they walk in
    // Persistent (duration=0.0): stays until we remove it manually.
    makeShowFloatingTextEvent("disp(spirit.bmp);", cast(float) SCREEN_W - 200.0f, caveEnterY, 0.0),
        makeParallelCompositeEvent([
            makeMoveEvent(OWNER_NOAH, 150.0f, 120.0f),
            makeCompositeEvent([ makeWaitTimeEvent(0.35), makeMoveEvent(OWNER_JAKE, 230.0f, 120.0f) ])
        ]),
        makeWaitTimeEvent(1.5)
    ]);

    // 31) Jake reacts: jump and comments about the glowing code-like letters
    events ~= makeCompositeEvent([ makeJumpEvent(OWNER_JAKE, true), makeDialogEvent(OWNER_JAKE, "ジェイク: あれ？光ってるコードの文字みたいなものが…？") ]);

    // 32) The floating text blinks faster and faster then becomes an animated spirit sprite
    events ~= makeCompositeEvent([ makeTransformFloatingTextEvent("disp(spirit.bmp);", "assets/sprites/spirit.bmp") ]);

    // 33) Noah reacts: jump and dialog
    events ~= makeCompositeEvent([ makeJumpEvent(OWNER_NOAH, true), makeDialogEvent(OWNER_NOAH, "ノア: うわっ！これ、僕たちのバグコードがモンスターになってるのかも…") ]);

    // 34) Jake reacts: jump and dialog
    events ~= makeCompositeEvent([ makeJumpEvent(OWNER_JAKE, true), makeDialogEvent(OWNER_JAKE, "ジェイク: つまり、直さなきゃいけないってことか！") ]);

    // 35) Black flashes faster and faster, then fades into cave2 with spirit scaling and dialog
    events ~= makeCompositeEvent([
        // Repeated flash toggles, getting faster
        makeFadeEvent(0.6), makeFadeInEvent(0.6),
        makeFadeEvent(0.45), makeFadeInEvent(0.45),
        makeFadeEvent(0.35), makeFadeInEvent(0.35),
        makeFadeEvent(0.25), makeFadeInEvent(0.25),
    // final full black
    makeFadeEvent(0.15),
    // While black, hide both actors (Noah & Jake)
    makeDespawnActorEvent(OWNER_NOAH), makeDespawnActorEvent(OWNER_JAKE),
        // Transition to cave2: change background while black
        makeChangeBackgroundEvent("assets/backgrounds/cave2.bmp"),
        // Ensure spirit sprite is at center and visible
        makeSpawnSpriteEvent("assets/sprites/spirit.bmp"),
        // Reveal cave2 while scaling spirit in parallel. The dialog should appear
        // only after the black fades back in and the player presses SPACE.
        makeParallelCompositeEvent([ makeFadeInEvent(2.0), makeScaleSpiritEvent(1.4, 2.0) ]),
        // Wait for player SPACE to continue and then show the dialog
        makeWaitForKeyEvent(SDLK_SPACE),
        makeDialogEvent(-1, "火のスピリットが近づいている。")
    ]);

    // 36) Hide any lingering dialog, then show two smaller stat boxes (Noah/Jake) at the bottom, persistent
    events ~= makeCompositeEvent([ makeHideDialogEvent(), makeShowStatBoxesEvent("ノア\nレベル 1\nHP: 16/16\nMP: 4/4", "ジェイク\nレベル 1\nHP: 16/16\nMP: 4/4", 0.0) ]);

    // 37) Jake attacks the fire spirit (dialog) - remove stat boxes at start of this event
    events ~= makeCompositeEvent([ makeDespawnStatBoxesEvent(), makeDialogEvent(-1, "ジェイクは火のスピリットをこうげきする。") ]);
    // 38) Nothing happens (dialog)
    events ~= makeDialogEvent(-1, "しかし何も起こらない。");
    // 39) Noah suggests using water (dialog)
    events ~= makeDialogEvent(OWNER_NOAH, "ノア: ジェイク、この化け物なんか炎でできてるように見えない。もしかしたら、水でたおすことができるかも？！");
    // 40) Jake: Good idea! (dialog)
    events ~= makeDialogEvent(OWNER_JAKE, "ジェイク：いい考え！");
    // 41) Jake takes out a water bottle and splashes the monster (dialog)
    events ~= makeDialogEvent(-1, "ジェイクはバックパックから水筒を取り出す。モンスターに水をかける。");
    // 42) Shake the spirit and show text (dialog shown while shake happens)
    events ~= makeCompositeEvent([
        makeParallelCompositeEvent([ makeShakeSpiritEvent(0.6, 6), makeDialogEvent(-1, "モンスターはさけび声をあげて消える。") ]),
        makeDespawnSpriteEvent("assets/sprites/spirit.bmp")
    ]);

    events ~= makeDialogEvent(-1, "ノアとジェイクはそれぞれ10 XPポイントをかくとくしました。");

    // Insert a dialogue showing Noah and Jake leveled up to Level 2
    events ~= makeDialogEvent(-1, "ノアとジェイクはレベル2にレベルアップし。");

    // 43) Fade to black (brief)
    events ~= makeCompositeEvent([ makeFadeEvent(0.6) ]);
    // 44) Back to layout like event 34, spawn sparkle where spirit was, and pulse
    events ~= makeCompositeEvent([
        makeChangeBackgroundEvent("assets/backgrounds/cave1.bmp"),
        // Hide dialog so we don't still show the old dialog box from earlier
        makeHideDialogEvent(),
        // Respawn actors if needed (ensure visibility) - teleport them to their original start positions
        makeTeleportEvent(OWNER_NOAH, noahOrigX, noahOrigY), makeTeleportEvent(OWNER_JAKE, jakeOrigX, jakeOrigY),
        // spawn sparkle where spirit was and animate it
        // Spawn a small sparkle and pulse subtly: slightly smaller amplitude and freq
        makeSpawnSpriteEvent("assets/sprites/sparkle.bmp"), makePulseSparkleEvent(0.0, 0.005, 1.0),
        // fade from black to reveal the scene
        makeFadeInEvent(0.6)
    ]);

    // 45) Noah reacts happily
    events ~= makeCompositeEvent([ makeJumpEvent(OWNER_NOAH, true), makeDialogEvent(OWNER_NOAH, "ノア：よかったあ... 二人で力を合わせたから、勝てたんだね。") ]);
    // 46) Jake responds
    events ~= makeCompositeEvent([ makeJumpEvent(OWNER_JAKE, true), makeDialogEvent(OWNER_JAKE, "ジェイク：そうだね！じゃ…宝物はどこだったっけ？") ]);
    // 47) Noah points out the sparkle / treasure
    events ~= makeDialogEvent(OWNER_NOAH, "ノア：見て、あそこに光っている点が見える？あれがきっと宝物だ。");
    // 48) Noah walks to the sparkle
    // Target X for characters to walk to the sparkle; match spawn location (slightly right and down from center)
    // Target coordinates for characters and moves to the sparkle location
    float sparkleTargetX = cast(float) SCREEN_W * 0.75f; // between middle and right edge
    float sparkleTargetY = (noahOrigY + jakeOrigY) / 2.0f + 12.0f; // between Noah & Jake, slightly lower
    events ~= makeCompositeEvent([ makeMoveEvent(OWNER_NOAH, sparkleTargetX, sparkleTargetY) ]);
    // 49) Noah jumps and sparkle disappears
    events ~= makeCompositeEvent([ makeJumpEvent(OWNER_NOAH, true), makeDespawnSpriteEvent("assets/sprites/sparkle.bmp") ]);
    // 50) Noah acquires the treasure (dialog)
    events ~= makeDialogEvent(-1, "ノアは宝物を手にいれる。");
    // 51) Jake walks to where the sparkle was
    events ~= makeCompositeEvent([ makeMoveEvent(OWNER_JAKE, sparkleTargetX, sparkleTargetY) ]);
    // 52) Jake jumps and inspects the treasure
    events ~= makeCompositeEvent([ makeJumpEvent(OWNER_JAKE, true), makeDialogEvent(OWNER_JAKE, "ジェイク：何かな。中をのぞいてみようか。") ]);

    // 53) Jake opens the box and finds a magic key (dialog)
    events ~= makeDialogEvent(-1, "ジェイクが箱を開けると、中にはまほうのかぎが入っていた。");
    // 54) Noah jumps and comments about the key
    events ~= makeCompositeEvent([ makeJumpEvent(OWNER_NOAH, true), makeDialogEvent(OWNER_NOAH, "ノア：このかぎで何ができるだろうか。") ]);
    // 55) Jake jumps and responds
    events ~= makeCompositeEvent([ makeJumpEvent(OWNER_JAKE, true), makeDialogEvent(OWNER_JAKE, "ジェイク：わかんない。それでも、とりあえずこのどうくつから出た方がいいよね。") ]);
    // 56) Noah and Jake walk to the right out of the screen (parallel)
    events ~= makeParallelCompositeEvent([ makeMoveEvent(OWNER_JAKE, groupExitX, 160.0f), makeMoveEvent(OWNER_NOAH, groupExitX, 160.0f) ]);

    // 57..59: placeholder small waits to space out the exit and prepare the fade
    events ~= makeWaitTimeEvent(0.4); // that's enough wait time, don't add more here

    // 60) Fade to black (same as event 20)
    events ~= makeCompositeEvent([ makeFadeEvent(2.0) ]);

    // 61) Reverse of event 28: Spawn Noah and Jake at the same positions they
    // disappeared at in event 28 (almostEndXNoah/almostEndXJake), on the same
    // forest2 background, then have them walk left off-screen and despawn.
    // Instead of walking off-screen, walk them left but stop earlier and
    // side-by-side (not overlapping). Choose positions similar to their
    // earlier 'enter' positions so they appear naturally placed.
    float groupLeftStopNoahX = 150.0f; // left-side stop X for Noah
    float groupLeftStopJakeX = 230.0f; // left-side stop X for Jake (parallel)
    events ~= makeCompositeEvent([
        // Use the arena background and spawn actors off-left to walk in
        makeChangeBackgroundEvent("assets/backgrounds/arena.bmp"),
        // Teleport them to off-left so they can walk in
        makeTeleportEvent(OWNER_NOAH, -200.0f, enterY),
        makeTeleportEvent(OWNER_JAKE, -200.0f, enterY),
        // Fade in to reveal them
        makeFadeInEvent(1.0),
        // Walk both in from the left and stop side-by-side (do not despawn)
        makeParallelCompositeEvent([
            makeCompositeEvent([ makeMoveEvent(OWNER_NOAH, groupLeftStopNoahX, 160.0f) ]),
            makeCompositeEvent([ makeWaitTimeEvent(0.25), makeMoveEvent(OWNER_JAKE, groupLeftStopJakeX, 160.0f) ])
        ])
    ]);

    // 62) Jake jumps and celebrates arrival at the arena
    events ~= makeCompositeEvent([ makeJumpEvent(OWNER_JAKE, true), makeDialogEvent(OWNER_JAKE, "ジェイク：やった！とうとう、アリーナに着いたところだ。作ったファイナルボスが竜じゃないか？") ]);

    // 63) Noah jumps and warns to prepare
    events ~= makeCompositeEvent([ makeJumpEvent(OWNER_NOAH, true), makeDialogEvent(OWNER_NOAH, "ノア：よし！まもなく戦いが始まるから、準備しろ。") ]);

    // 64) Dragon (final boss) appears from upper-right and moves into the arena
    float dragonTargetX = cast(float) SCREEN_W - 280.0f; // move in to near the center-right
    float dragonTargetY = cast(float) SCREEN_H / 2.0f; // middle area (enter from middle-right)
    events ~= makeCompositeEvent([
        makeSpawnSpriteEvent("assets/sprites/dragon.bmp"),
        makeMoveEventXY(OWNER_DRAGON, dragonTargetX, dragonTargetY, 100.0f),
        // Dialog announcing the dragon is approaching
        makeDialogEvent(-1, "竜がが近づいている。")
    ]);

    // 65) Noah jumps and the dragon shakes noticeably
    events ~= makeCompositeEvent([ makeJumpEvent(OWNER_NOAH, true), makeShakeEvent(OWNER_DRAGON, 0.9, 22) ]);

    // 66) Jake jumps and the dragon shakes noticeably
    events ~= makeCompositeEvent([ makeJumpEvent(OWNER_JAKE, true), makeShakeEvent(OWNER_DRAGON, 0.9, 22) ]);

    // 67) Dialog box: '30分を過ぎて、まだ勝てない。'
    events ~= makeDialogEvent(-1, "30分を過ぎて、まだ勝てない。");

    // 68) Noah jumps and dialog complaining their attacks don't work
    events ~= makeCompositeEvent([ makeJumpEvent(OWNER_NOAH, true), makeDialogEvent(OWNER_NOAH, "ノア：どうして僕たちのこうげきが成功しないんだ？！") ]);

    // 69) Jake jumps and speculates about AI
    events ~= makeCompositeEvent([ makeJumpEvent(OWNER_JAKE, true), makeDialogEvent(OWNER_JAKE, "ジェイク：えっと…AIを使ったかも…") ]);

    // 70) Noah jumps and urges to cooperate on escape plan
    events ~= makeCompositeEvent([ makeJumpEvent(OWNER_NOAH, true), makeDialogEvent(OWNER_NOAH, "ノア：はやく！手遅れになる前に、協力してしゅうりょう方法を考えないと!") ]);

    // 71) Jake jumps and remembers emergency escape feature
    events ~= makeCompositeEvent([ makeJumpEvent(OWNER_JAKE, true), makeDialogEvent(OWNER_JAKE, "ジェイク：ねえ、ノア、テスト用にしゅうりょう方法を作ったのを思い出した！でも、どうやって使えばいいのか思い出せないんだけど…") ]);

    // 72) Noah explains the button sequence
    events ~= makeCompositeEvent([ makeJumpEvent(OWNER_NOAH, true), makeDialogEvent(OWNER_NOAH, "ノア：そう！使うには、キャラクターを上→下→上→左→右→下と動かす必要があるんだ。") ]);

    // 73) Jake: hurry and perform the sequence
    events ~= makeCompositeEvent([ makeJumpEvent(OWNER_JAKE, true), makeDialogEvent(OWNER_JAKE, "ジェイク：はやく、 一緒にやらなきゃ! ドラゴンが向かって飛んで来ています！") ]);

    // 74) Perform emergency escape move sequence in parallel for Noah and Jake
    float moveAmt = 40.0f;
    events ~= makeParallelCompositeEvent([
        makeCompositeEvent([
            makeMoveByEventY(OWNER_NOAH, -moveAmt, 80.0f),
            makeMoveByEventY(OWNER_NOAH, moveAmt, 80.0f),
            makeMoveByEventY(OWNER_NOAH, -moveAmt, 80.0f),
            makeMoveByEvent(OWNER_NOAH, -moveAmt, 80.0f),
            makeMoveByEvent(OWNER_NOAH, moveAmt, 80.0f),
            makeMoveByEventY(OWNER_NOAH, moveAmt, 80.0f)
        ]),
        makeCompositeEvent([
            makeMoveByEventY(OWNER_JAKE, -moveAmt, 80.0f),
            makeMoveByEventY(OWNER_JAKE, moveAmt, 80.0f),
            makeMoveByEventY(OWNER_JAKE, -moveAmt, 80.0f),
            makeMoveByEvent(OWNER_JAKE, -moveAmt, 80.0f),
            makeMoveByEvent(OWNER_JAKE, moveAmt, 80.0f),
            makeMoveByEventY(OWNER_JAKE, moveAmt, 80.0f)
        ])
    ]);

    // 75) Noah turns into a glow and shortly after Jake follows; glows pulse like sparkles
    events ~= makeCompositeEvent([
        makeSpawnGlowEvent(OWNER_NOAH),
        // Make the pulse for glow more subtle but faster: smaller amplitude, higher frequency
        makePulseGlowEvent(OWNER_NOAH, 0.0, 0.03, 3.0), // persistent pulse
        makeWaitTimeEvent(0.4),
        makeSpawnGlowEvent(OWNER_JAKE),
        makePulseGlowEvent(OWNER_JAKE, 0.0, 0.03, 3.0)
    ]);

    // 76) The two glows shoot up off the screen rapidly and despawn
    float shootUpAmt = cast(float) SCREEN_H + 300.0f;
    events ~= makeCompositeEvent([
        makeParallelCompositeEvent([
            makeCompositeEvent([ makeMoveByEventYGlow(OWNER_NOAH, -shootUpAmt, 800.0f), makeDespawnGlowEvent(OWNER_NOAH) ]),
            makeCompositeEvent([ makeMoveByEventYGlow(OWNER_JAKE, -shootUpAmt, 800.0f), makeDespawnGlowEvent(OWNER_JAKE) ])
        ])
    ]);

    // 77) Fade to black (brief)
    events ~= makeCompositeEvent([ makeFadeEvent(0.6) ]);

    // (Floating text moved into event 30 so it appears when entering the cave.)

    // Allow auto-skip for debugging using environment variable DEBUG_SKIP_TO_EVENT
    // e.g., DEBUG_SKIP_TO_EVENT=30 will jump to event 30 at startup.
    string debugSkipEnv = "";
    try {
        debugSkipEnv = environment["DEBUG_SKIP_TO_EVENT"];
    } catch (Exception) {
        // missing environment variable; that's fine
    }
    if (debugSkipEnv.length > 0) {
        try {
            int ev = to!int(debugSkipEnv);
            if (ev >= 1 && ev <= cast(int) events.length) {
                nextEventIndex = cast(size_t)(ev - 1);
                writeln("========================================");
                writeln("DEBUG: Auto-skipped to event ", ev, "! Press SPACE to start event ", ev, " (auto-skip)");
                writeln("========================================");
            }
        } catch (Exception) {
            // ignore invalid environment var
        }
    }

    // helper to update events
    // Start an event (moved here so it can reference runtime vars)
    void startEvent(Event e, bool isTop = true) {
        if (e is null) return;
        e.started = true;
        e.finished = false;
        e.childIndex = 0;
        if (isTop) {
            scriptActive = true;
            activeEvent = e;
        }
        writeln("startEvent: kind=", e.kind, " owner=", e.owner, " isTop=", isTop);

        // Start background music only on event 0 (first SPACE press)
        // Note: afplay doesn't support seek, so we use pre-trimmed rpg_trimmed.wav
        if (isTop && !bgMusicPlaying) {
            // nextEventIndex is 0-indexed, so event 0 is index 0
            size_t currentEventNum = nextEventIndex; // This is the event that just started (0-indexed)
            if (currentEventNum == 0) { // Only on event 0
                if (exists(rpgWavPath)) {
                    try {
                        import std.process : Config;
                        // Play rpg.wav in the background
                        auto pid = spawnProcess(["afplay", rpgWavPath], std.stdio.stdin, std.stdio.stdout, std.stdio.stderr, null, Config.detached);
                        bgMusicPid = pid.processID;
                        bgMusicPlaying = true;
                        currentBgMusicPath = rpgWavPath;
                        writeln("DEBUG: Started rpg.wav background music, pid=", bgMusicPid);
                    } catch (Exception ex) {
                        writeln("ERROR: Failed to start background music: ", ex.msg);
                    }
                }
            }
        }

        // Event-start audio triggers
        if (isTop) {
            size_t evNum = nextEventIndex;
            // Event 76: play zoom.wav when glows start flying
            if (evNum == 76) {
                if (exists(zoomWavPath)) {
                    try {
                        import std.process : Config;
                        auto pid = spawnProcess(["afplay", zoomWavPath], std.stdio.stdin, std.stdio.stdout, std.stdio.stderr, null, Config.detached);
                        writeln("DEBUG: Played zoom.wav at event 76 start, pid=", pid.processID);
                    } catch (Exception ex) {
                        writeln("ERROR: Failed to play zoom.wav: ", ex.msg);
                    }
                }
            }
        }

        // For jump events: trigger the associated jump now
        if (e.kind == EventKind.Jump) {
            if (e.owner == OWNER_JAKE) {
                if (!jakeJumping) { jakeJumping = true; jakeJumpTimer = 0.0; }
            } else if (e.owner == OWNER_NOAH) {
                if (!noahJumping) { noahJumping = true; noahJumpTimer = 0.0; }
            }
            // Mark event done immediately unless the caller asked to wait for jump completion
            if (!e.waitForJumpFinish) e.finished = true;
        }
        // For dialog events: show dialog
        else if (e.kind == EventKind.Dialog) {
            showDialog(e.owner, e.text);
            // Play attack.wav when Jake attacks the fire spirit
            if (e.text == "ジェイクは火のスピリットをこうげきする。") {
                if (exists(attackWavPath)) {
                    try {
                        import std.process : Config;
                        auto pid = spawnProcess(["afplay", attackWavPath], std.stdio.stdin, std.stdio.stdout, std.stdio.stderr, null, Config.detached);
                        writeln("DEBUG: Played attack.wav, pid=", pid.processID);
                    } catch (Exception ex) {
                        writeln("ERROR: Failed to play attack.wav: ", ex.msg);
                    }
                }
            }
            // Play item.wav when Noah acquires treasure
            else if (e.text == "ノアは宝物を手にいれる。") {
                if (exists(itemWavPath)) {
                    try {
                        import std.process : Config;
                        auto pid = spawnProcess(["afplay", itemWavPath], std.stdio.stdin, std.stdio.stdout, std.stdio.stderr, null, Config.detached);
                        writeln("DEBUG: Played item.wav, pid=", pid.processID);
                    } catch (Exception ex) {
                        writeln("ERROR: Failed to play item.wav: ", ex.msg);
                    }
                }
            }
        }
        // MoveTo: set startX/startY runtime value
        else if (e.kind == EventKind.MoveTo) {
            // If this MoveTo targets a 'followOwner', resolve the target at start time
            if (e.followOwner >= 0) {
                if (e.followOwner == OWNER_JAKE) {
                    if (e.moveX) e.targetX = jakeX;
                    if (e.moveY) e.targetY = jakeY;
                } else if (e.followOwner == OWNER_NOAH) {
                    if (e.moveX) e.targetX = noahX;
                    if (e.moveY) e.targetY = noahY;
                } else if (e.followOwner == OWNER_SLIME) {
                    if (e.moveX) e.targetX = slimeX;
                    if (e.moveY) e.targetY = slimeY;
                }
            }
            if (e.owner == OWNER_JAKE) {
                if (e.moveX) e.startX = jakeX;
                if (e.moveY) e.startY = jakeY;
                // mark scripted movement for Jake so the walking animation plays
                jakeScriptedMoving = true;
            } else if (e.owner == OWNER_NOAH) {
                if (e.moveX) e.startX = noahX;
                if (e.moveY) e.startY = noahY;
                // mark scripted movement for Noah
                noahScriptedMoving = true;
            } else if (e.owner == OWNER_SLIME) {
                // Recalculate slime Y to center it between Noah and Jake at the moment the event starts
                slimeY = ((noahY + (noahHf * 0.5f)) + (jakeY + (jakeHf * 0.5f))) * 0.5f - (64.0f / 2.0f);
                if (e.moveX) e.startX = slimeX;
                if (e.moveY) e.startY = slimeY;
                slimeScriptedMoving = true;
                writeln("*** SLIME EVENT STARTED! Moving from X=", slimeX, " to targetX=", e.targetX, " ***");
            } else if (e.owner == OWNER_DRACKY) {
                if (e.moveX) e.startX = drackyX;
                if (e.moveY) e.startY = drackyY;
                drackyScriptedMoving = true;
            } else if (e.owner == OWNER_DRAGON) {
                if (e.moveX) e.startX = dragonX;
                if (e.moveY) e.startY = dragonY;
                dragonScriptedMoving = true;
            } else {
                // fallback: treat others as Noah
                if (e.moveX) e.startX = noahX;
                if (e.moveY) e.startY = noahY;
            }
        }
        else if (e.kind == EventKind.MoveBy) {
            // Convert relative delta into an absolute MoveTo targeting the owner's current position + delta
            // Record current owner position as startX/startY and set target accordingly
            if (e.moveTargetGlow && e.owner == OWNER_NOAH) { e.startX = noahGlowX; e.startY = noahGlowY; }
            else if (e.moveTargetGlow && e.owner == OWNER_JAKE) { e.startX = jakeGlowX; e.startY = jakeGlowY; }
            else if (!e.moveTargetGlow && e.owner == OWNER_JAKE) { e.startX = jakeX; e.startY = jakeY; }
            else if (!e.moveTargetGlow && e.owner == OWNER_NOAH) { e.startX = noahX; e.startY = noahY; }
            else if (e.owner == OWNER_SLIME) { e.startX = slimeX; e.startY = slimeY; }
            else if (e.owner == OWNER_DRACKY) { e.startX = drackyX; e.startY = drackyY; }
            else if (e.owner == OWNER_DRAGON) { e.startX = dragonX; e.startY = dragonY; }
            // Compute absolute targets
            if (e.moveX) e.targetX = e.startX + e.deltaX;
            if (e.moveY) e.targetY = e.startY + e.deltaY;
            // rewrite this event as MoveTo so existing logic handles the rest
            e.kind = EventKind.MoveTo;
            // Re-enter startEvent to initialize MoveTo's runtime start values properly
            startEvent(e, isTop);
            return;
        }
        else if (e.kind == EventKind.SpawnSign) {
            // Display the sign on the right side of the screen
            signVisible = true;
            signX = cast(float) SCREEN_W - 150.0f;
            // Place sign vertically between Noah and Jake if possible
            signY = ((noahY + (noahHf * 0.5f)) + (jakeY + (jakeHf * 0.5f))) * 0.5f - (64.0f / 2.0f);
            e.finished = true; // immediate
        }
        else if (e.kind == EventKind.SpawnSprite) {
            if (e.spawnSprite.length >= 10 && e.spawnSprite[$ - 10 .. $] == "dracky.bmp") {
                drackyVisible = true;
                drackyX = cast(float) SCREEN_W + 60.0f; // spawn off-right
                drackyY = -100.0f; // spawn off-top
                drackyScriptedMoving = false;
                writeln("SpawnSprite: dracky.bmp -> drackyVisible, X=", drackyX, " Y=", drackyY);
            } else if (e.spawnSprite.length >= 10 && e.spawnSprite[$ - 10 .. $] == "spirit.bmp") {
                spiritVisible = true;
                spiritX = cast(float) SCREEN_W / 2.0f;
                spiritY = cast(float) SCREEN_H / 2.0f;
                spiritScale = 1.0f;
            } else if (e.spawnSprite.length >= 10 && e.spawnSprite[$ - 10 .. $] == "dragon.bmp") {
                dragonVisible = true;
                dragonX = cast(float) SCREEN_W + 400.0f; // spawn further off the right so bigger dragon enters smoothly
                dragonY = cast(float) SCREEN_H / 2.0f; // spawn at vertical middle-right
                dragonFacingLeft = true; // when entering from right, face left
                dragonFrame = 0;
                dragonLastFrameTime = SDL_GetTicks();
            } else if (e.spawnSprite.length >= 8 && e.spawnSprite[$ - 8 .. $] == "glow.bmp") {
                // Spawn a glow attached to the given actor; hide the actor sprite so it appears to transform
                if (e.owner == OWNER_NOAH) {
                    noahGlowVisible = true;
                    noahGlowX = noahX;
                    noahGlowY = noahY;
                    noahGlowScale = 0.5f;
                    noahGlowBaseScale = noahGlowScale;
                    noahGlowPulseActive = false;
                    noahGlowPulseAmp = 0.0;
                    noahGlowPulseFreq = 0.0;
                    noahVisible = false;
                    writeln("SpawnGlow: OWNER_NOAH -> noahGlowVisible", " X=", noahGlowX, " Y=", noahGlowY);
                } else if (e.owner == OWNER_JAKE) {
                    jakeGlowVisible = true;
                    jakeGlowX = jakeX;
                    jakeGlowY = jakeY;
                    jakeGlowScale = 0.5f;
                    jakeGlowBaseScale = jakeGlowScale;
                    jakeGlowPulseActive = false;
                    jakeGlowPulseAmp = 0.0;
                    jakeGlowPulseFreq = 0.0;
                    jakeVisible = false;
                    writeln("SpawnGlow: OWNER_JAKE -> jakeGlowVisible", " X=", jakeGlowX, " Y=", jakeGlowY);
                }
            } else if (e.spawnSprite.length >= 11 && e.spawnSprite[$ - 11 .. $] == "sparkle.bmp") {
                sparkleVisible = true;
                // Place sparkle at the configured sparkle target location (set earlier)
                sparkleX = sparkleTargetX;
                sparkleY = sparkleTargetY;
                    // Spawn the sparkle smaller (slightly smaller than before)
                    sparkleScale = 0.03f; // slightly smaller base scale
                sparkleBaseScale = sparkleScale;
            }
            e.finished = true;
        }
        else if (e.kind == EventKind.DespawnSprite) {
            if (e.spawnSprite.length >= 10 && e.spawnSprite[$ - 10 .. $] == "dracky.bmp") {
                drackyVisible = false;
                drackyScriptedMoving = false;
            } else if (e.spawnSprite.length >= 10 && e.spawnSprite[$ - 10 .. $] == "spirit.bmp") {
                spiritVisible = false;
                spiritFrame = 0;
                // Stop battle.wav before playing victory.wav
                if (bgMusicPlaying && bgMusicPid > 0) {
                    try {
                        import core.sys.posix.signal : kill, SIGTERM;
                        kill(bgMusicPid, SIGTERM);
                        writeln("DEBUG: Stopped battle.wav before victory, pid=", bgMusicPid);
                    } catch (Exception ex) {
                        writeln("DEBUG: Could not stop bg music: ", ex.msg);
                    }
                    bgMusicPlaying = false;
                    bgMusicPid = -1;
                    currentBgMusicPath = "";
                }
                // Play victory.wav when spirit is defeated
                if (exists(victoryWavPath)) {
                    try {
                        import std.process : Config;
                        auto pid = spawnProcess(["afplay", victoryWavPath], std.stdio.stdin, std.stdio.stdout, std.stdio.stderr, null, Config.detached);
                        writeln("DEBUG: Played victory.wav on spirit despawn, pid=", pid.processID);
                    } catch (Exception ex) {
                        writeln("ERROR: Failed to play victory.wav: ", ex.msg);
                    }
                }
            } else if (e.spawnSprite.length >= 10 && e.spawnSprite[$ - 10 .. $] == "dragon.bmp") {
                dragonVisible = false;
                dragonFrame = 0;
                dragonScriptedMoving = false;
            } else if (e.spawnSprite.length >= 8 && e.spawnSprite[$ - 8 .. $] == "glow.bmp") {
                // despawn owner-specific glow if owner is supplied; otherwise despawn both
                if (e.owner == OWNER_NOAH) {
                    noahGlowVisible = false;
                    noahGlowScale = 1.0f; noahGlowBaseScale = 1.0f;
                    noahGlowPulseActive = false; noahGlowPulseAmp = 0.0; noahGlowPulseFreq = 0.0; noahGlowPulseTimer = 0.0;
                    writeln("DespawnGlow: OWNER_NOAH -> hidden");
                } else if (e.owner == OWNER_JAKE) {
                    jakeGlowVisible = false;
                    jakeGlowScale = 1.0f; jakeGlowBaseScale = 1.0f;
                    jakeGlowPulseActive = false; jakeGlowPulseAmp = 0.0; jakeGlowPulseFreq = 0.0; jakeGlowPulseTimer = 0.0;
                    writeln("DespawnGlow: OWNER_JAKE -> hidden");
                } else {
                                        writeln("DespawnGlow: both owners cleared");
                    noahGlowVisible = false; jakeGlowVisible = false;
                    noahGlowScale = 1.0f; jakeGlowScale = 1.0f; noahGlowBaseScale = 1.0f; jakeGlowBaseScale = 1.0f;
                    noahGlowPulseActive = false; jakeGlowPulseActive = false; noahGlowPulseAmp = 0.0; jakeGlowPulseAmp = 0.0;
                }
            } else if (e.spawnSprite.length >= 11 && e.spawnSprite[$ - 11 .. $] == "sparkle.bmp") {
                sparkleVisible = false;
                sparkleScale = 1.0f;
                sparkleBaseScale = 1.0f;
                // stop pulsing when sparkle despawns
                sparklePulseActive = false;
                sparklePulseAmp = 0.0;
                sparklePulseFreq = 0.0;
                sparklePulseTimer = 0.0;
            } else if (e.spawnSprite.length >= 8 && e.spawnSprite[$ - 8 .. $] == "sign.bmp") {
                signVisible = false;
            }
            e.finished = true;
        }
        else if (e.kind == EventKind.DespawnActor) {
            // Hide specific actor (Noah or Jake)
            if (e.owner == OWNER_NOAH) {
                noahVisible = false;
                noahScriptedMoving = false;
            } else if (e.owner == OWNER_JAKE) {
                jakeVisible = false;
                jakeScriptedMoving = false;
            }
            e.finished = true;
        }
        else if (e.kind == EventKind.ShowFloatingText) {
            // Create a floating text instance and create its texture (if TTF available)
            FloatingText ft = new FloatingText(e.text, e.targetX, e.targetY, e.waitDuration);
            int tw = 0; int th = 0;
            ft.tex = createTextTexture(e.text, tw, th);
            if (ft.tex !is null) { ft.w = tw; ft.h = th; }
            ft.elapsed = 0.0;
            floatingTexts ~= ft;
            // store pointer in the Event so we can cleanup when it finishes
            e.spawnText = ft;
            e.waitElapsed = 0.0;
            // If duration <= 0, treat as persistent (do not auto-remove). Finish
            // the event immediately so it doesn't block serial composites. If
            // duration > 0, leave the event unfinished so updateEvent will
            // auto-finish it after the duration.
            if (e.waitDuration <= 0.0) {
                e.finished = true;
            } else {
                e.finished = false;
            }
        }
    else if (e.kind == EventKind.DespawnFloatingText) {
            // Remove the first floating text matching the provided text string
            bool removed = false;
            foreach (ft; floatingTexts) {
                if (ft.text == e.text) { removeFloatingText(ft); removed = true; break; }
            }
            e.finished = true;
        }
    else if (e.kind == EventKind.HideDialog) {
            // Immediately hide any dialog currently shown
            hideDialog();
            e.finished = true;
        }
    else if (e.kind == EventKind.TransformFloatingText) {
            // Find the floating text by exact text match
            FloatingText found = null;
            foreach (ft; floatingTexts) {
                if (ft.text == e.text) { found = ft; break; }
            }
            if (found is null) {
                writeln("TransformFloatingText: floating text not found for \"", e.text, "\"");
                e.finished = true;
            } else {
                e.spawnText = found;
                found.visible = true;
                // Ensure timing values are initialized
                if (e.customF <= 0.0) e.customF = 0.6; // seconds
                if (e.customI <= 0) e.customI = 12; // toggles before transform
                e.waitElapsed = 0.0;
                e.finished = false; // remain active while blinks happen
                writeln("TransformFloatingText: starting for text=\"", e.text, "\" sprite=", e.spawnSprite);
            }
        }
        else if (e.kind == EventKind.ShowStatBoxes) {
            // create stat boxes and optionally make textures for each
            statBoxesVisible = true;
            statBoxLeftText = e.textLeft;
            statBoxRightText = e.textRight;
                // create textures if TTF available. Use a wrapped width based on the box width
                if (ttfAvailable && ttfFont !is null) {
                    int w=0,h=0;
                    // compute the box widths as the renderer will compute them so the text wraps correctly
                    float boxW = ((cast(float) SCREEN_W - statBoxMarginH * 2.0f - statBoxBetween) / 2.0f) - statBoxExtraShrink;
                    float availW = boxW - statBoxPad * 2.0f;
                    int wrapPixels = cast(int) availW;
                    if (wrapPixels < 16) wrapPixels = 16; // avoid degenerate wrap widths
                    statBoxLeftTex = createWrappedTextTexture(statBoxLeftText, wrapPixels, w, h);
                    if (statBoxLeftTex !is null) { statBoxLeftW = w; statBoxLeftH = h; }
                    statBoxRightTex = createWrappedTextTexture(statBoxRightText, wrapPixels, w, h);
                    if (statBoxRightTex !is null) { statBoxRightW = w; statBoxRightH = h; }
                }
            e.waitElapsed = 0.0;
            // persistent if duration <= 0
            if (e.waitDuration <= 0.0) e.finished = true; else e.finished = false;
        }
        else if (e.kind == EventKind.DespawnStatBoxes) {
            removeStatBoxes();
            e.finished = true;
        }
        else if (e.kind == EventKind.ScaleSpirit) {
            // Record starting scale
            e.startX = spiritScale;
            e.waitElapsed = 0.0;
            e.finished = false;
        }
    else if (e.kind == EventKind.PulseSparkle) {
            // Start a persistent sparkle pulse; do not block composite events
            sparklePulseActive = true;
            sparklePulseAmp = e.customF;
            sparklePulseFreq = cast(double) e.targetX;
            sparklePulseTimer = 0.0;
            // finish so it doesn't block serial composites
            e.finished = true;
        }
        else if (e.kind == EventKind.PulseGlow) {
            // Start a göw pulse for specific owner and do not block composites
            if (e.owner == OWNER_NOAH) {
                noahGlowPulseActive = true;
                noahGlowPulseAmp = e.customF;
                noahGlowPulseFreq = cast(double) e.targetX;
                noahGlowPulseTimer = 0.0;
                // preserve base scale
            } else if (e.owner == OWNER_JAKE) {
                jakeGlowPulseActive = true;
                jakeGlowPulseAmp = e.customF;
                jakeGlowPulseFreq = cast(double) e.targetX;
                jakeGlowPulseTimer = 0.0;
            }
            e.finished = true;
        }
        else if (e.kind == EventKind.ShakeSpirit) {
            // Record original position and begin shaking. Default to spirit,
            // but support the dragon if the event's owner is set accordingly.
            if (e.owner == OWNER_DRAGON) {
                e.startX = dragonX;
                e.startY = dragonY;
            } else {
                e.startX = spiritX;
                e.startY = spiritY;
            }
            e.waitElapsed = 0.0;
            e.finished = false;
            // Play hit.wav when shake starts
            if (exists(hitWavPath)) {
                try {
                    import std.process : Config;
                    auto pid = spawnProcess(["afplay", hitWavPath], std.stdio.stdin, std.stdio.stdout, std.stdio.stderr, null, Config.detached);
                    writeln("DEBUG: Played hit.wav at ShakeSpirit start, pid=", pid.processID);
                } catch (Exception ex) {
                    writeln("ERROR: Failed to play hit.wav: ", ex.msg);
                }
            }
        }
    else if (e.kind == EventKind.ChangeBackground) {
            // Change current background texture pointer to the one matching the requested path
            curBgPath = e.spawnSprite;
            SDL_Texture* t = textureForPath(e.spawnSprite);
            if (t !is null) {
                curBgTex = t;
            }
        SDL_Texture* expectedCB = textureForPath(e.spawnSprite);
        writeln("ChangeBackground: set curBgPath=", curBgPath, " curBgTex ptr=", cast(size_t) curBgTex,
            " expected ptr=", cast(size_t) expectedCB,
            " result=", (curBgTex == expectedCB ? "match" : "mismatch"));
            e.finished = true;
        }
        else if (e.kind == EventKind.Teleport) {
            if (e.owner == OWNER_JAKE) { jakeX = e.targetX; jakeY = e.targetY; jakeVisible = true; }
            else if (e.owner == OWNER_NOAH) { noahX = e.targetX; noahY = e.targetY; noahVisible = true; }
            else if (e.owner == OWNER_SLIME) { slimeX = e.targetX; slimeY = e.targetY; }
            else if (e.owner == OWNER_DRACKY) { drackyX = e.targetX; drackyY = e.targetY; drackyVisible = true; }
            writeln("Teleport: owner=", e.owner, " targetX=", e.targetX, " targetY=", e.targetY);
            e.finished = true;
        }
        else if (e.kind == EventKind.FadeFromBlack) {
            e.waitElapsed = 0.0;
            screenFadeAlpha = 255.0f;
            writeln("FadeFromBlack: started with duration=", e.waitDuration, " seconds; initial alpha=", screenFadeAlpha);
        }
        else if (e.kind == EventKind.Composite) {
            // start children
            if (e.children.length > 0) {
                if (e.parallelChildren) {
                    // Start all children at once as non-top-level events
                    foreach (child; e.children) startEvent(child, false);
                } else {
                    // start first child only
                    startEvent(e.children[0], false);
                }
            }
        }
        // WaitForKey: nothing to start; update loop will detect
        else if (e.kind == EventKind.WaitTime) {
            e.waitElapsed = 0.0;
        }
        else if (e.kind == EventKind.FadeToBlack) {
            e.waitElapsed = 0.0;
            // ensure screen fade starts at 0
            screenFadeAlpha = 0.0f;
        }
    }

    void finishActiveEvent() {
        if (activeEvent is null) { scriptActive = false; return; }
        // for composite events, finish child and then handle children
        Event e = activeEvent;
        // if composite and child was finished, attempt to move to next child
        if (e.kind == EventKind.Composite) {
            if (e.childIndex < e.children.length) {
                // walk through children and increment index when a child is finished
                while (e.childIndex < e.children.length && e.children[e.childIndex].finished) {
                    e.childIndex++;
                }
                if (e.childIndex >= e.children.length) {
                    e.finished = true;
                } else {
                    // start next child
                    startEvent(e.children[e.childIndex], false);
                    return;
                }
            }
        }
        // hide dialog if it was dialog
        if (e.kind == EventKind.Dialog) hideDialog();
        // if this event spawned a floating text and the event was an
        // auto-removing one (waitDuration > 0), remove it now. Persistent
        // floating texts (waitDuration <= 0.0) remain until DespawnFloatingText
        // is invoked.
        if (e.kind == EventKind.ShowFloatingText && e.spawnText !is null && e.waitDuration > 0.0) {
            FloatingText ft = e.spawnText;
            removeFloatingText(ft);
            e.spawnText = null;
        }
        // if this event created stat boxes and it was an auto-removing one, remove them
        if (e.kind == EventKind.ShowStatBoxes && e.waitDuration > 0.0) {
            removeStatBoxes();
        }
        e.finished = true;
        // reset activeEvent and continue
        activeEvent = null;
        scriptActive = false;
        nextEventIndex++;

        // Helper to stop background music
        void stopBgMusic() {
            if (bgMusicPlaying && bgMusicPid > 0) {
                try {
                    import core.sys.posix.signal : kill, SIGTERM;
                    kill(bgMusicPid, SIGTERM);
                    writeln("DEBUG: Killed background music process pid=", bgMusicPid);
                } catch (Exception ex) {
                    writeln("DEBUG: Could not kill bg music: ", ex.msg);
                }
                bgMusicPlaying = false;
                bgMusicPid = -1;
            }
        }
        // Helper to start background music
        void startBgMusic(string path) {
            stopBgMusic();
            if (exists(path)) {
                try {
                    import std.process : Config;
                    auto pid = spawnProcess(["afplay", path], std.stdio.stdin, std.stdio.stdout, std.stdio.stderr, null, Config.detached);
                    bgMusicPid = pid.processID;
                    bgMusicPlaying = true;
                    currentBgMusicPath = path;
                    writeln("DEBUG: Started background music: ", path, " pid=", bgMusicPid);
                } catch (Exception ex) {
                    writeln("ERROR: Failed to start background music: ", ex.msg);
                }
            } else {
                writeln("WARNING: Audio file not found: ", path);
            }
        }
        // Helper to play a sound effect (optionally just first N seconds)
        void playSfx(string path, float duration = 0.0) {
            if (exists(path)) {
                try {
                    import std.process : Config;
                    import std.conv : to;
                    if (duration > 0.0) {
                        auto pid = spawnProcess(["afplay", "-t", duration.to!string, path], std.stdio.stdin, std.stdio.stdout, std.stdio.stderr, null, Config.detached);
                        writeln("DEBUG: Played SFX (duration=", duration, "): ", path, " pid=", pid.processID);
                    } else {
                        auto pid = spawnProcess(["afplay", path], std.stdio.stdin, std.stdio.stdout, std.stdio.stderr, null, Config.detached);
                        writeln("DEBUG: Played SFX: ", path, " pid=", pid.processID);
                    }
                } catch (Exception ex) {
                    writeln("ERROR: Failed to play SFX: ", ex.msg);
                }
            } else {
                writeln("WARNING: SFX file not found: ", path);
            }
        }
        // (SFX triggers moved to startEvent for proper timing)
        // Helper to check if background music process is still running
        bool isBgMusicProcessRunning() {
            if (bgMusicPid <= 0) return false;
            try {
                import core.sys.posix.signal : kill;
                // kill with signal 0 checks if process exists without killing it
                int result = kill(bgMusicPid, 0);
                return result == 0;
            } catch (Exception) {
                return false;
            }
        }
        // Check if background music ended and restart it (looping)
        if (bgMusicPlaying && currentBgMusicPath.length > 0 && !isBgMusicProcessRunning()) {
            writeln("DEBUG: Background music ended, restarting: ", currentBgMusicPath);
            startBgMusic(currentBgMusicPath);
        }

        // Event-based audio triggers (nextEventIndex is the event that just finished + 1)
        // Event 20: stop rpg_trimmed.wav (black screen), and play first second of map.wav
        if (nextEventIndex == 20) {
            stopBgMusic();
            currentBgMusicPath = "";
            playSfx(mapWavPath, 1.0);
        }
        // NOTE: Event 29 behavior removed; rpg_trimmed.wav is now stopped at event 20
        // and will be restarted at event 21 (see below).
        else if (nextEventIndex == 21) {
            // Restart RPG background music after the brief black screen at event 20
            startBgMusic(rpgWavPath);
        }
        // Event 29: play first second of map.wav as a transition
        else if (nextEventIndex == 29) {
            playSfx(mapWavPath, 1.0);
        }
        // Event 30: start cave.wav as background music
        else if (nextEventIndex == 30) {
            startBgMusic(caveWavPath);
        }
        // Event 35: start battle.wav as background music
        else if (nextEventIndex == 35) {
            startBgMusic(battleWavPath);
        }
        // Event 42 previously stopped the battle music too early (before the Shake/Hit sequence).
        // Move the stop to occur after the ShakeSpirit completes (nextEventIndex == 43)
        // so the music stops after the hit SFX plays and before victory.wav.
        else if (nextEventIndex == 43) {
            stopBgMusic();
            currentBgMusicPath = "";
        }
        // Event 44: play levelup.wav
        else if (nextEventIndex == 44) {
            playSfx(levelupWavPath);
        }
        // Event 45: after fade to black, start cave.wav again
        else if (nextEventIndex == 45) {
            startBgMusic(caveWavPath);
        }
        // Event 50: item SFX handled when the corresponding dialog is shown
        // Event 60: play first second of map.wav
        else if (nextEventIndex == 60) {
            playSfx(mapWavPath, 1.0);
        }
        // Event 61: start boss.wav as background music
        else if (nextEventIndex == 61) {
            startBgMusic(bossWavPath);
        }
        // Events 65, 66: hit.wav is played when ShakeSpirit starts (in startEvent)
        // Event 76: zoom.wav is played at event START (in startEvent)
        // Event 77: stop background music, play first second of map.wav
        else if (nextEventIndex == 77) {
            stopBgMusic();
            currentBgMusicPath = "";
            playSfx(mapWavPath, 1.0);
        }
    }
    void updateEvent(Event e, double dt) {
        if (e.finished) return;
        if (e.kind == EventKind.Composite) {
            if (e.parallelChildren) {
                // Start and update all children in parallel
                bool anyNotStarted = false;
                foreach (index, ref child; e.children) {
                    if (!child.started) {
                        // Use startEvent so children get their full initialization logic
                        startEvent(child, false);
                        writeln("Composite (parallel): starting child index=", index, " kind=", child.kind);
                    }
                    updateEvent(child, dt);
                    // If a child is a ShowFloatingText with auto-remove enabled and
                    // it finished, remove the floating text so it doesn't linger.
                    if (child.finished && child.kind == EventKind.ShowFloatingText && child.spawnText !is null && child.waitDuration > 0.0) {
                        FloatingText ft = child.spawnText;
                        removeFloatingText(ft);
                        child.spawnText = null;
                    }
                }
                // All children updated; finish if all are finished
                bool allFinished = true;
                foreach (child; e.children) { if (!child.finished) { allFinished = false; break; } }
                if (allFinished) e.finished = true;
                return;
            }
            // ensure childIndex within range
            if (e.childIndex >= e.children.length) { e.finished = true; return; }
            Event child = e.children[e.childIndex];
            if (!child.started) {
                // Start the child using the main startEvent logic so it receives the
                // same initialization (Teleport/Spawn/ChangeBackground/etc.).
                startEvent(child, false);
                writeln("Composite: starting child index=", e.childIndex, " kind=", child.kind);
                // For consistency, also ensure that the 'scripted-moving' flags are set
                // if the child is a MoveTo (startEvent already marks this, but keeping
                // this here ensures correctness if startEvent's logic changes).
                if (child.kind == EventKind.MoveTo) {
                    if (child.owner == OWNER_JAKE) jakeScriptedMoving = true;
                    else if (child.owner == OWNER_NOAH) noahScriptedMoving = true;
                    else if (child.owner == OWNER_SLIME) slimeScriptedMoving = true;
                    else if (child.owner == OWNER_DRACKY) drackyScriptedMoving = true;
                }
            }
            // update current child
            updateEvent(child, dt);
            if (child.finished) {
                    writeln("Composite: child index=", e.childIndex, " finished kind=", child.kind);
                // hide dialog if child was dialog
                if (child.kind == EventKind.Dialog) hideDialog();
                if (child.kind == EventKind.ShowFloatingText && child.spawnText !is null && child.waitDuration > 0.0) {
                    FloatingText ft = child.spawnText;
                    removeFloatingText(ft);
                    child.spawnText = null;
                }
                e.childIndex++;
                if (e.childIndex >= e.children.length) e.finished = true;
            }
            return;
        }
        // non-composite event updates
        switch (e.kind) {
            case EventKind.Dialog:
                // Wait until dialogWaitingForSpace becomes false (user pressed space)
                if (!dialogWaitingForSpace) {
                    e.finished = true;
                }
                break;
                case EventKind.MoveTo:
                float ms = e.speed > 0.0001f ? e.speed : SPEED;
                if (!e.moveX && !e.moveY) { e.finished = true; break; }
                if (e.owner == OWNER_JAKE) {
                    if (e.moveTargetGlow) {
                        double cx = jakeGlowX;
                        double cy = jakeGlowY;
                        double dx = e.moveX ? (cast(double) e.targetX - cx) : 0.0;
                        double dy = e.moveY ? (cast(double) e.targetY - cy) : 0.0;
                        double dist = sqrt(dx*dx + dy*dy);
                        double step = cast(double) ms * dt;
                        if (dist <= step || dist <= 0.0001) {
                            if (e.moveX) jakeGlowX = e.targetX;
                            if (e.moveY) jakeGlowY = e.targetY;
                            e.finished = true;
                        } else {
                            double nx = dx / dist;
                            double ny = dy / dist;
                            jakeGlowX = cast(float) (cx + nx * step);
                            jakeGlowY = cast(float) (cy + ny * step);
                        }
                        break; // finished handling glow movement
                    }
                    double cx = jakeX;
                    double cy = jakeY;
                    double dx = e.moveX ? (cast(double) e.targetX - cx) : 0.0;
                    double dy = e.moveY ? (cast(double) e.targetY - cy) : 0.0;
                    double dist = sqrt(dx*dx + dy*dy);
                    double step = cast(double) ms * dt;
                    // Face the direction of movement when moving horizontally
                    if (e.moveX) jakeFacingLeft = dx < 0;
                    if (dist <= step || dist <= 0.0001) {
                        if (e.moveX) jakeX = e.targetX;
                        if (e.moveY) jakeY = e.targetY;
                        // the scripted movement is done
                        if (e.owner == OWNER_JAKE) jakeScriptedMoving = false;
                        else if (e.owner == OWNER_NOAH) noahScriptedMoving = false;
                        e.finished = true;
                    } else {
                        double nx = dx / dist;
                        double ny = dy / dist;
                        jakeX = cast(float) (cx + nx * step);
                        jakeY = cast(float) (cy + ny * step);
                    }
                } else if (e.owner == OWNER_NOAH) {
                    if (e.moveTargetGlow) {
                        double cx = noahGlowX;
                        double cy = noahGlowY;
                        double dx = e.moveX ? (cast(double) e.targetX - cx) : 0.0;
                        double dy = e.moveY ? (cast(double) e.targetY - cy) : 0.0;
                        double dist = sqrt(dx*dx + dy*dy);
                        double step = cast(double) ms * dt;
                        if (dist <= step || dist <= 0.0001) {
                            if (e.moveX) noahGlowX = e.targetX;
                            if (e.moveY) noahGlowY = e.targetY;
                            e.finished = true;
                        } else {
                            double nx = dx / dist;
                            double ny = dy / dist;
                            noahGlowX = cast(float) (cx + nx * step);
                            noahGlowY = cast(float) (cy + ny * step);
                        }
                        break; // finished handling glow movement
                    }
                    double cx = noahX;
                    double cy = noahY;
                    double dx = e.moveX ? (cast(double) e.targetX - cx) : 0.0;
                    double dy = e.moveY ? (cast(double) e.targetY - cy) : 0.0;
                    double dist = sqrt(dx*dx + dy*dy);
                    double step = cast(double) ms * dt;
                    // Face the direction of movement when moving horizontally
                    if (e.moveX) noahFacingLeft = dx < 0;
                    if (dist <= step || dist <= 0.0001) {
                        if (e.moveX) noahX = e.targetX;
                        if (e.moveY) noahY = e.targetY;
                        // the scripted movement is done
                        if (e.owner == OWNER_NOAH) noahScriptedMoving = false;
                        e.finished = true;
                    } else {
                        double nx = dx / dist;
                        double ny = dy / dist;
                        noahX = cast(float) (cx + nx * step);
                        noahY = cast(float) (cy + ny * step);
                    }
                } else if (e.owner == OWNER_SLIME) {
                    double cx = slimeX;
                    double cy = slimeY;
                    double dx = e.moveX ? (cast(double) e.targetX - cx) : 0.0;
                    double dy = e.moveY ? (cast(double) e.targetY - cy) : 0.0;
                    double dist = sqrt(dx*dx + dy*dy);
                    double step = cast(double) ms * dt;
                    if (dist <= step || dist <= 0.0001) {
                        if (e.moveX) slimeX = e.targetX;
                        if (e.moveY) slimeY = e.targetY;
                        // the scripted movement is done
                        slimeScriptedMoving = false;
                        writeln("Slime MoveTo: FINISHED at slimeX=", slimeX);
                        e.finished = true;
                    } else {
                        double nx = dx / dist;
                        double ny = dy / dist;
                        slimeX = cast(float) (cx + nx * step);
                        slimeY = cast(float) (cy + ny * step);
                    }
                }
                else if (e.owner == OWNER_DRACKY) {
                    double cx = drackyX;
                    double cy = drackyY;
                    double dx = e.moveX ? (cast(double) e.targetX - cx) : 0.0;
                    double dy = e.moveY ? (cast(double) e.targetY - cy) : 0.0;
                    double dist = sqrt(dx*dx + dy*dy);
                    double step = cast(double) ms * dt;
                    if (dist <= step || dist <= 0.0001) {
                        if (e.moveX) drackyX = e.targetX;
                        if (e.moveY) drackyY = e.targetY;
                        drackyScriptedMoving = false;
                        e.finished = true;
                    } else {
                        double nx = dx / dist;
                        double ny = dy / dist;
                        drackyX = cast(float) (cx + nx * step);
                        drackyY = cast(float) (cy + ny * step);
                    }
                }
                else if (e.owner == OWNER_DRAGON) {
                    double cx = dragonX;
                    double cy = dragonY;
                    double dx = e.moveX ? (cast(double) e.targetX - cx) : 0.0;
                    double dy = e.moveY ? (cast(double) e.targetY - cy) : 0.0;
                    double dist = sqrt(dx*dx + dy*dy);
                    double step = cast(double) ms * dt;
                    if (dist <= step || dist <= 0.0001) {
                        if (e.moveX) dragonX = e.targetX;
                        if (e.moveY) dragonY = e.targetY;
                        dragonScriptedMoving = false;
                        e.finished = true;
                    } else {
                        double nx = dx / dist;
                        double ny = dy / dist;
                        dragonX = cast(float) (cx + nx * step);
                        dragonY = cast(float) (cy + ny * step);
                        // Face the direction of horizontal movement
                        if (e.moveX) dragonFacingLeft = dx < 0;
                    }
                }
                break;
            case EventKind.MoveBy:
                // MoveBy will be converted to MoveTo in startEvent; update loop should treat it similarly to MoveTo
                // Since startEvent rewrites MoveBy to MoveTo the rest of the switch won't be reached normally
                break;
            case EventKind.WaitForKey:
                // nothing done here; keyDown sets the event as finished
                break;
            case EventKind.WaitTime:
            e.waitElapsed += dt;
            if (e.waitElapsed >= e.waitDuration) e.finished = true;
            break;
            case EventKind.ShowFloatingText:
                e.waitElapsed += dt;
                if (e.spawnText !is null) {
                    FloatingText ft = e.spawnText;
                    ft.elapsed += dt;
                }
                if (e.waitElapsed >= e.waitDuration) e.finished = true;
                break;
            case EventKind.ShowStatBoxes:
                e.waitElapsed += dt;
                if (e.waitElapsed >= e.waitDuration && e.waitDuration > 0.0) {
                    e.finished = true;
                }
                break;
            case EventKind.Jump:
                // If waiting for jump completion, keep the event alive until the
                // actor's jump completes. Otherwise, finish immediately.
                if (!e.waitForJumpFinish) {
                    e.finished = true;
                } else {
                    if (e.owner == OWNER_JAKE) {
                        if (!jakeJumping) e.finished = true;
                    } else if (e.owner == OWNER_NOAH) {
                        if (!noahJumping) e.finished = true;
                    } else {
                        e.finished = true;
                    }
                }
                break;
            case EventKind.FadeToBlack:
                e.waitElapsed += dt;
                if (e.waitElapsed >= e.waitDuration) {
                    screenFadeAlpha = 255.0f;
                    e.finished = true;
                    writeln("FadeToBlack: finished; screenFadeAlpha=", screenFadeAlpha);
                } else {
                    screenFadeAlpha = cast(float) ((e.waitElapsed / e.waitDuration) * 255.0);
                }
                break;
            case EventKind.FadeFromBlack:
                e.waitElapsed += dt;
                if (e.waitElapsed >= e.waitDuration) {
                    screenFadeAlpha = 0.0f;
                    e.finished = true;
                    // Verify that the currently desired background path matches the curBgTex pointer
                    SDL_Texture* expected = textureForPath(curBgPath);
                    if (expected !is null && curBgTex != expected) {
                        curBgTex = expected;
                        writeln("FadeFromBlack: corrected curBgTex to match curBgPath=", curBgPath);
                    }
                    writeln("FadeFromBlack: finished; screenFadeAlpha=", screenFadeAlpha, " curBgPath=", curBgPath, " curBgTex==bgTex2? ", (curBgTex == bgTex2 ? "yes" : "no"));
                    writeln("  FadeFromBlack pointers: curBgTex=", cast(size_t) curBgTex, " expected=", cast(size_t) expected, " bgTex=", cast(size_t) bgTex, " bgTex2=", cast(size_t) bgTex2);
                } else {
                    screenFadeAlpha = cast(float) ((1.0 - (e.waitElapsed / e.waitDuration)) * 255.0);
                }
                break;
            case EventKind.PulseGlow:
                e.waitElapsed += dt;
                // For PulseGlow, amplitude stored in customF, freq in targetX
                double ampG = e.customF;
                double freqG = cast(double) e.targetX;
                if (freqG <= 0.0) freqG = 2.0;
                if (e.owner == OWNER_NOAH) {
                    double baseScaleN = cast(double) noahGlowBaseScale;
                    if (baseScaleN <= 0.0) baseScaleN = 1.0;
                    double pN = sin(e.waitElapsed * freqG * 6.283185307179586);
                    noahGlowScale = cast(float) (baseScaleN + ampG * pN);
                    if (e.waitDuration > 0.0 && e.waitElapsed >= e.waitDuration) {
                        noahGlowScale = cast(float) baseScaleN;
                        e.finished = true;
                    }
                } else if (e.owner == OWNER_JAKE) {
                    double baseScaleJ = cast(double) jakeGlowBaseScale;
                    if (baseScaleJ <= 0.0) baseScaleJ = 1.0;
                    double pJ = sin(e.waitElapsed * freqG * 6.283185307179586);
                    jakeGlowScale = cast(float) (baseScaleJ + ampG * pJ);
                    if (e.waitDuration > 0.0 && e.waitElapsed >= e.waitDuration) {
                        jakeGlowScale = cast(float) baseScaleJ;
                        e.finished = true;
                    }
                }
                break;
            case EventKind.TransformFloatingText:
                e.waitElapsed += dt;
                if (e.spawnText is null) { e.finished = true; break; }
                FloatingText ft = e.spawnText;
                if (e.waitElapsed >= e.customF) {
                    e.waitElapsed = 0.0;
                    // Toggle visibility
                    ft.visible = !ft.visible;
                    // Reduce interval so the blink gets faster
                    e.customI -= 1;
                    // Make it faster: multiply by 0.75
                    e.customF = e.customF * 0.75;
                    if (e.customF < 0.02) e.customF = 0.02; // avoid insane small intervals
                }
                // When done with toggles, transform into sprite
                if (e.customI <= 0) {
                    // store the position
                    float tx = ft.x;
                    float ty = ft.y;
                    removeFloatingText(ft);
                    e.spawnText = null;
                    // Spawn spirit sprite at the same position
                    if (spiritSpritesheet !is null) {
                        spiritVisible = true;
                        spiritX = tx;
                        spiritY = ty;
                        spiritFrame = 0;
                        spiritLastFrameTime = SDL_GetTicks();
                    }
                    e.finished = true;
                }
                break;
            case EventKind.ScaleSpirit:
                e.waitElapsed += dt;
                if (e.waitElapsed >= e.waitDuration || e.waitDuration <= 0.0) {
                    spiritScale = e.targetX;
                    e.finished = true;
                } else {
                    double p = e.waitElapsed / e.waitDuration;
                    spiritScale = cast(float) (e.startX + (cast(double) e.targetX - e.startX) * p);
                }
                break;
            case EventKind.PulseSparkle:
                e.waitElapsed += dt;
                // amplitude stored in customF, freq in targetX
                double ampS = e.customF;
                double freqS = cast(double) e.targetX;
                double baseScale = e.startX;
                if (baseScale <= 0.0) baseScale = 1.0;
                if (freqS <= 0.0) freqS = 2.0;
                // compute sin-based scale offset
                double p = sin(e.waitElapsed * freqS * 6.283185307179586);
                sparkleScale = cast(float) (baseScale + ampS * p);
                if (e.waitDuration > 0.0 && e.waitElapsed >= e.waitDuration) {
                    sparkleScale = baseScale;
                    e.finished = true;
                }
                break;
            case EventKind.ShakeSpirit:
                e.waitElapsed += dt;
                // amplitude in pixels stored in customI
                double amp = cast(double) e.customI;
                // quick shake frequency
                double freq = 60.0; // high frequency
                // compute small horizontal and vertical offsets
                double offx = amp * sin(e.waitElapsed * freq * 6.283185307179586);
                double offy = amp * 0.5 * sin(e.waitElapsed * freq * 3.141592653589793);
                if (e.owner == OWNER_DRAGON) {
                    dragonX = e.startX + cast(float) offx;
                    dragonY = e.startY + cast(float) offy;
                } else {
                    spiritX = e.startX + cast(float) offx;
                    spiritY = e.startY + cast(float) offy;
                }
                if (e.waitElapsed >= e.waitDuration) {
                    // restore exact position
                    if (e.owner == OWNER_DRAGON) {
                        dragonX = e.startX;
                        dragonY = e.startY;
                    } else {
                        spiritX = e.startX;
                        spiritY = e.startY;
                    }
                    e.finished = true;
                }
                break;
            default: break;
        }
    }
    bool running = true;
    // SDL_GetTicks returns a 64-bit value on some platforms; use ulong
    ulong lastTicks = SDL_GetTicks();
    while (running) {
        SDL_Event event;
        while (SDL_PollEvent(&event) != 0) {
            switch (event.type) {
                case SDL_EventType.quit:
                    running = false;
                    break;
                case SDL_EventType.keyDown:
                    // Avoid repeat presses toggling state if we only check keydown
                    switch (event.key.key) {
                        // Noah (WASD)
                        case SDLK_W: nUp = true; break;
                        case SDLK_S: nDown = true; break;
                        case SDLK_A: nLeft = true; break;
                        case SDLK_D: nRight = true; break;
                        // Jake (arrow keys)
                        case SDLK_UP: jUp = true; break;
                        case SDLK_DOWN: jDown = true; break;
                        case SDLK_LEFT: jLeft = true; break;
                        case SDLK_RIGHT: jRight = true; break;
                        case SDLK_ESCAPE: running = false; break;
                        case SDLK_SPACE:
                            if (!event.key.repeat) {
                                // If a dialog is visible and waiting, reveal or finish it
                                if (dialogVisible && dialogWaitingForSpace) {
                                    if (dialogVisibleBytes < dialogText.length) {
                                        // Reveal the whole dialog immediately (fast-forward)
                                        dialogVisibleBytes = dialogText.length;
                                        dialogRevealTimer = 0.0;
                                    } else {
                                        // Fully revealed, so finish the dialog
                                        dialogWaitingForSpace = false;
                                    }
                                } else if (!scriptActive) {
                                    // start next scripted event
                                    if (nextEventIndex < events.length) {
                                        startEvent(events[nextEventIndex]);
                                    }
                                }
                            }
                            break;
                        case SDLK_N:
                            if (!event.key.repeat && !noahJumping) {
                                noahJumping = true;
                                noahJumpTimer = 0.0;
                                noahJumpOffset = 0.0f;
                            }
                            break;
                        case SDLK_J:
                            if (!event.key.repeat && !jakeJumping) {
                                jakeJumping = true;
                                jakeJumpTimer = 0.0;
                                jakeJumpOffset = 0.0f;
                            }
                            break;
                        case SDLK_8:
                            // Debug shortcut: skip to event 8 (slime entry)
                            if (!event.key.repeat && !scriptActive) {
                                nextEventIndex = 7; // 0-indexed, so event 8 is index 7
                                writeln("========================================");
                                writeln("DEBUG: Skipped to event 8! Press SPACE to start the slime entry.");
                                writeln("========================================");
                            }
                            break;
                        case SDLK_2:
                            // Debug shortcut: skip to event 21
                            if (!event.key.repeat && !scriptActive) {
                                nextEventIndex = 20; // 0-indexed, so event 21 is index 20
                                writeln("========================================");
                                writeln("DEBUG: Skipped to event 21! Press SPACE to start event 21 (forest2)");
                                writeln("========================================");
                            }
                            break;
                        case SDLK_3:
                            // Debug shortcut: skip to event 28
                            if (!event.key.repeat && !scriptActive) {
                                nextEventIndex = 27; // 0-indexed, so event 28 is index 27
                                writeln("========================================");
                                writeln("DEBUG: Skipped to event 28! Press SPACE to start event 28 (exit)");
                                writeln("========================================");
                            }
                            break;
                        case SDLK_4:
                            // Debug shortcut: skip to event 30
                            if (!event.key.repeat && !scriptActive) {
                                nextEventIndex = 29; // 0-indexed, so event 30 is index 29
                                writeln("========================================");
                                writeln("DEBUG: Skipped to event 30! Press SPACE to start event 30 (cave1)");
                                writeln("========================================");
                            }
                            break;
                        case SDLK_5:
                            // Debug shortcut: skip to event 31
                            if (!event.key.repeat && !scriptActive) {
                                nextEventIndex = 30; // 0-indexed, so event 31 is index 30
                                writeln("========================================");
                                writeln("DEBUG: Skipped to event 31! Press SPACE to start event 31 (Jake comment)");
                                writeln("========================================");
                            }
                            break;
                        case SDLK_6:
                            // Debug shortcut: skip to event 32 (floating text -> spirit)
                            if (!event.key.repeat && !scriptActive) {
                                nextEventIndex = 31; // 0-indexed, so event 32 is index 31
                                writeln("========================================");
                                writeln("DEBUG: Skipped to event 32! Press SPACE to start event 32 (transform text->spirit)");
                                writeln("========================================");
                            }
                            break;
                        case SDLK_7:
                            // Debug shortcut: skip to event 35 (cave2 reveal)
                            if (!event.key.repeat && !scriptActive) {
                                nextEventIndex = 34; // 0-indexed, so event 35 is index 34
                                writeln("========================================");
                                writeln("DEBUG: Skipped to event 35! Press SPACE to start event 35 (cave2 reveal)");
                                writeln("========================================");
                            }
                            break;
                        case SDLK_9:
                            // Debug shortcut: skip to event 36 (stat boxes)
                            if (!event.key.repeat && !scriptActive) {
                                nextEventIndex = 35; // 0-indexed, so event 36 is index 35
                                writeln("========================================");
                                writeln("DEBUG: Skipped to event 36! Press SPACE to start event 36 (stat boxes)");
                                writeln("========================================");
                            }
                            break;
                        default: break;
                    }
                    // Additional script-key handling: WaitForKey
                    if (activeEvent !is null) {
                        if (activeEvent.kind == EventKind.WaitForKey && activeEvent.waitKey == event.key.key) {
                            activeEvent.finished = true;
                        } else if (activeEvent.kind == EventKind.Composite) {
                            if (activeEvent.childIndex < activeEvent.children.length) {
                                Event child = activeEvent.children[activeEvent.childIndex];
                                if (child.kind == EventKind.WaitForKey && child.waitKey == event.key.key) {
                                    child.finished = true;
                                }
                            }
                        }
                    }
                    break;
                case SDL_EventType.keyUp:
                    switch (event.key.key) {
                        // Noah (WASD)
                        case SDLK_W: nUp = false; break;
                        case SDLK_S: nDown = false; break;
                        case SDLK_A: nLeft = false; break;
                        case SDLK_D: nRight = false; break;
                        // Jake (arrow keys)
                        case SDLK_UP: jUp = false; break;
                        case SDLK_DOWN: jDown = false; break;
                        case SDLK_LEFT: jLeft = false; break;
                        case SDLK_RIGHT: jRight = false; break;
                        default: break;
                    }
                    break;
                default:
                    break;
            }
        }

    ulong now = SDL_GetTicks();
        double dt = (now - lastTicks) / 1000.0; // seconds
        lastTicks = now;

    // Update Noah
        float ndx = 0.0f;
        float ndy = 0.0f;
        if (nLeft) ndx -= SPEED;
        if (nRight) ndx += SPEED;
        if (nUp) ndy -= SPEED;
        if (nDown) ndy += SPEED;
        if (!scriptActive && noahVisible) {
            // adjust facing for keyboard movement
            if (ndx < 0) noahFacingLeft = true;
            else if (ndx > 0) noahFacingLeft = false;
            noahX += ndx * cast(float) dt;
            noahY += ndy * cast(float) dt;
        }

        // Noah animation: toggle flip state while moving
    bool nMoving = nLeft || nRight || nUp || nDown || noahScriptedMoving;
        if (nMoving) {
            noahAnimTimer += dt;
            if (noahAnimTimer >= ANIM_INTERVAL) {
                noahAnimTimer -= ANIM_INTERVAL;
                noahWalkPhase = !noahWalkPhase;
            }
        } else {
            noahAnimTimer = 0.0;
            noahWalkPhase = false;
        }

        // Noah jump update
        if (noahJumping) {
            noahJumpTimer += dt;
            if (noahJumpTimer >= JUMP_DURATION) {
                noahJumping = false;
                noahJumpTimer = 0.0;
                noahJumpOffset = 0.0f;
            } else {
                double p = noahJumpTimer / JUMP_DURATION;
                if (p <= 0.5) {
                    noahJumpOffset = -cast(float)(JUMP_HEIGHT * (p / 0.5));
                } else {
                    noahJumpOffset = -cast(float)(JUMP_HEIGHT * (1.0 - (p - 0.5) / 0.5));
                }
            }
        }

    // Update Jake
        float jdx = 0.0f;
        float jdy = 0.0f;
        if (jLeft) jdx -= SPEED;
        if (jRight) jdx += SPEED;
        if (jUp) jdy -= SPEED;
        if (jDown) jdy += SPEED;
        if (!scriptActive && jakeVisible) {
            // adjust facing for keyboard movement
            if (jdx < 0) jakeFacingLeft = true;
            else if (jdx > 0) jakeFacingLeft = false;
            jakeX += jdx * cast(float) dt;
            jakeY += jdy * cast(float) dt;
        }

        // Jake animation: toggle walk-phase while moving (keyboard or scripted)
        bool jMoving = jLeft || jRight || jUp || jDown || jakeScriptedMoving;
        if (jMoving) {
            jakeAnimTimer += dt;
            if (jakeAnimTimer >= ANIM_INTERVAL) {
                jakeAnimTimer -= ANIM_INTERVAL;
                jakeWalkPhase = !jakeWalkPhase;
            }
        } else {
            jakeAnimTimer = 0.0;
            jakeWalkPhase = false;
        }

        // Jake jump update
        if (jakeJumping) {
            jakeJumpTimer += dt;
            if (jakeJumpTimer >= JUMP_DURATION) {
                jakeJumping = false;
                jakeJumpTimer = 0.0;
                jakeJumpOffset = 0.0f;
            } else {
                double p = jakeJumpTimer / JUMP_DURATION;
                if (p <= 0.5) {
                    jakeJumpOffset = -cast(float)(JUMP_HEIGHT * (p / 0.5));
                } else {
                    jakeJumpOffset = -cast(float)(JUMP_HEIGHT * (1.0 - (p - 0.5) / 0.5));
                }
            }
        }

        // Slime animation update (cycles through frames like the example)
        ulong slimeNow = SDL_GetTicks();
        if (slimeNow - slimeLastFrameTime >= SLIME_FRAME_DELAY) {
            slimeFrame++;
            if (slimeFrame >= SLIME_TOTAL_FRAMES) slimeFrame = 0;
            slimeLastFrameTime = slimeNow;
        }

        // Dracky float timer for subtle bobbing effect
        if (drackyVisible) {
            drackyFloatTimer += dt;
        }

        // Spirit animation update (looping spritesheet)
        if (spiritVisible && spiritSpritesheet !is null) {
            ulong now2 = SDL_GetTicks();
            if (now2 - spiritLastFrameTime >= SPIRIT_FRAME_DELAY) {
                spiritFrame++;
                if (spiritFrame >= SPIRIT_TOTAL_FRAMES) spiritFrame = 0;
                spiritLastFrameTime = now2;
            }
        }

        // Sparkle pulse update
        if (sparklePulseActive && sparkleVisible) {
            sparklePulseTimer += dt;
            double amp = sparklePulseAmp;
            double freq = sparklePulseFreq;
            if (freq <= 0.0) freq = 2.0;
            double s = sin(sparklePulseTimer * freq * 6.283185307179586);
            // Use the fixed base so pulsing doesn't accumulate or drift
            double base = cast(double) sparkleBaseScale;
            // Adjust current scale (temporary) WITHOUT modifying base stored value
            double cur = base + amp * s;
            sparkleScale = cast(float) cur;
        }

        // Dialogue audio is handled by Mix_PlayChannelTimed (stops automatically)

        // No clamping: allow sprites to move off-screen

        // Update any active scripted event
        if (activeEvent !is null) {
            updateEvent(activeEvent, dt);
            if (activeEvent.finished) finishActiveEvent();
        }

        // Typewriter effect: reveal characters over time
        if (dialogVisible && dialogVisibleBytes < dialogText.length) {
            dialogRevealTimer += dt;
            while (dialogRevealTimer >= DIALOG_CHAR_INTERVAL && dialogVisibleBytes < dialogText.length) {
                dialogRevealTimer -= DIALOG_CHAR_INTERVAL;
                size_t nextLen = utf8NextCharLen(dialogText, dialogVisibleBytes);
                if (nextLen == 0) { dialogVisibleBytes = dialogText.length; break; }
                dialogVisibleBytes += nextLen;
            }
        }

        // Render
        SDL_SetRenderDrawColor(ren, 0, 0, 0, 255);
        SDL_RenderClear(ren);

    // Draw background (scale to fill screen) using SDL_FRect + SDL_RenderTexture (SDL3)
    SDL_FRect bgRect;
    bgRect.x = 0.0f;
    bgRect.y = 0.0f;
    bgRect.w = cast(float) SCREEN_W;
    bgRect.h = cast(float) SCREEN_H;
    SDL_RenderTexture(ren, curBgTex, null, &bgRect);

    if (noahVisible) {
        SDL_FRect noahRect;
        noahRect.x = cast(float) noahX;
        noahRect.y = cast(float) (noahY + noahJumpOffset);
        noahRect.w = noahWf;
        noahRect.h = noahHf;
        // Select texture: walking vs idle
        SDL_Texture* curNoahTex = nMoving ? noahWalkTex : noahIdleTex;
        bool noahRenderFlip = noahFacingLeft ^ noahWalkPhase;
        SDL_RenderTextureRotated(ren, curNoahTex, null, &noahRect, 0.0, null, noahRenderFlip ? SDL_FLIP_HORIZONTAL : SDL_FLIP_NONE);
    }

    // Noah/Jake glow pulse update (non-blocking)
    if (noahGlowPulseActive && noahGlowVisible) {
        noahGlowPulseTimer += dt;
        double gamp = noahGlowPulseAmp;
        double gfreq = noahGlowPulseFreq;
        if (gfreq <= 0.0) gfreq = 2.0;
        double gn = sin(noahGlowPulseTimer * gfreq * 6.283185307179586);
        double base = cast(double) noahGlowBaseScale;
        double cur = base + gamp * gn;
        noahGlowScale = cast(float) cur;
    }
    if (jakeGlowPulseActive && jakeGlowVisible) {
        jakeGlowPulseTimer += dt;
        double gamp2 = jakeGlowPulseAmp;
        double gfreq2 = jakeGlowPulseFreq;
        if (gfreq2 <= 0.0) gfreq2 = 2.0;
        double gj = sin(jakeGlowPulseTimer * gfreq2 * 6.283185307179586);
        double base2 = cast(double) jakeGlowBaseScale;
        double cur2 = base2 + gamp2 * gj;
        jakeGlowScale = cast(float) cur2;
    }

    // Dragon animation update (looping spritesheet with 7 frames)
    if (dragonVisible && dragonTex !is null) {
        ulong nowD = SDL_GetTicks();
        if (nowD - dragonLastFrameTime >= DRAGON_FRAME_DELAY) {
            dragonFrame++;
            if (dragonFrame >= DRAGON_TOTAL_FRAMES) dragonFrame = 0;
            dragonLastFrameTime = nowD;
        }
    }

    if (jakeVisible) {
        SDL_FRect jakeRect;
        jakeRect.x = cast(float) jakeX;
        jakeRect.y = cast(float) (jakeY + jakeJumpOffset);
        jakeRect.w = jakeWf;
        jakeRect.h = jakeHf;
        SDL_Texture* curJakeTex = jMoving ? jakeWalkTex : jakeIdleTex;
        bool jakeRenderFlip = jakeFacingLeft ^ jakeWalkPhase;
        SDL_RenderTextureRotated(ren, curJakeTex, null, &jakeRect, 0.0, null, jakeRenderFlip ? SDL_FLIP_HORIZONTAL : SDL_FLIP_NONE);
    }

    // Draw slime - animated from spritesheet (17 frames)
    if (slimeSpritesheet !is null) {
        // Calculate which frame (row, col) in the spritesheet
        int col = slimeFrame % SLIME_COLS;
        int row = slimeFrame / SLIME_COLS;
        
        // Source rectangle: which frame to extract from spritesheet
        SDL_FRect srcRect;
        srcRect.x = cast(float)(col * SLIME_FRAME_WIDTH);
        srcRect.y = cast(float)(row * SLIME_FRAME_HEIGHT);
        srcRect.w = cast(float)SLIME_FRAME_WIDTH;
        srcRect.h = cast(float)SLIME_FRAME_HEIGHT;
        
    // Destination rectangle: where to draw on screen (smaller size)
        SDL_FRect slimeRect;
        slimeRect.x = slimeX;
        slimeRect.y = slimeY;
    slimeRect.w = 64.0f;  // Smaller size
    slimeRect.h = 64.0f;
        
        SDL_RenderTexture(ren, slimeSpritesheet, &srcRect, &slimeRect);
    }

    // Draw sign if spawned
    if (signVisible && signTex !is null) {
        SDL_FRect signRect;
        signRect.x = signX;
        signRect.y = signY;
        signRect.w = 64.0f;
        signRect.h = 64.0f;
        SDL_RenderTexture(ren, signTex, null, &signRect);
    }

    // Draw dracky if spawned
    if (drackyVisible && drackyTex !is null) {
        float drawY = drackyY + cast(float) (sin(drackyFloatTimer * 3.0) * 6.0);
        SDL_FRect drackyRect;
        drackyRect.x = drackyX;
        drackyRect.y = drawY;
        drackyRect.w = 64.0f;
        drackyRect.h = 64.0f;
        SDL_RenderTexture(ren, drackyTex, null, &drackyRect);
    }

    // Draw dragon animated sprite if visible
    if (dragonVisible && dragonTex !is null) {
        int dW = texWidth(dragonTex);
        int dH = texHeight(dragonTex);
        int frameW = 0;
        int frameH = 0;
        if (DRAGON_COLS > 0) frameW = dW / DRAGON_COLS;
        if (DRAGON_ROWS > 0) frameH = dH / DRAGON_ROWS;
        int col = dragonFrame % DRAGON_COLS;
        int row = dragonFrame / DRAGON_COLS;
        SDL_FRect srcRect;
        srcRect.x = cast(float) (col * frameW);
        srcRect.y = cast(float) (row * frameH);
        srcRect.w = cast(float) frameW;
        srcRect.h = cast(float) frameH;
        // Destination size - make the dragon larger
    SDL_FRect dstRect;
    dstRect.w = 384.0f;
    dstRect.h = 384.0f;
        dstRect.x = dragonX - (dstRect.w / 2.0f);
        dstRect.y = dragonY - (dstRect.h / 2.0f);
        // Use rotated render API to allow mirroring horizontally
        SDL_RenderTextureRotated(ren, dragonTex, &srcRect, &dstRect, 0.0, null, dragonFacingLeft ? SDL_FLIP_HORIZONTAL : SDL_FLIP_NONE);
    }

    // Draw spirit animated sprite if visible
    if (spiritVisible && spiritSpritesheet !is null) {
        int sW = texWidth(spiritSpritesheet);
        int sH = texHeight(spiritSpritesheet);
        int frameW = 0;
        int frameH = 0;
        if (SPIRIT_COLS > 0) frameW = sW / SPIRIT_COLS;
        if (SPIRIT_ROWS > 0) frameH = sH / SPIRIT_ROWS;
        int col = spiritFrame % SPIRIT_COLS;
        int row = spiritFrame / SPIRIT_COLS;
        SDL_FRect srcRect;
        srcRect.x = cast(float) (col * frameW);
        srcRect.y = cast(float) (row * frameH);
        srcRect.w = cast(float) frameW;
        srcRect.h = cast(float) frameH;
    // destination size - scale to something reasonable (64x64) scaled by spiritScale
    SDL_FRect dstRect;
    dstRect.w = 64.0f * spiritScale;
    dstRect.h = 64.0f * spiritScale;
        dstRect.x = spiritX - (dstRect.w / 2.0f);
        dstRect.y = spiritY - (dstRect.h / 2.0f);
        SDL_RenderTexture(ren, spiritSpritesheet, &srcRect, &dstRect);
    }

    // Draw sparkle sprite if visible (simple single-frame sprite with pulsing scale)
    if (sparkleVisible && sparkleTex !is null) {
        int sw = texWidth(sparkleTex);
        int sh = texHeight(sparkleTex);
        SDL_FRect sRect;
        float sWf = cast(float) sw * sparkleScale;
        float sHf = cast(float) sh * sparkleScale;
        sRect.x = sparkleX - (sWf / 2.0f);
        sRect.y = sparkleY - (sHf / 2.0f);
        sRect.w = sWf;
        sRect.h = sHf;
        SDL_RenderTexture(ren, sparkleTex, null, &sRect);
    }

    // Draw glow for Noah if visible
    if (noahGlowVisible && glowTex !is null) {
        int gw = texWidth(glowTex);
        int gh = texHeight(glowTex);
        SDL_FRect gRect;
        float gWf = cast(float) gw * noahGlowScale;
        float gHf = cast(float) gh * noahGlowScale;
        gRect.x = noahGlowX - (gWf / 2.0f);
        gRect.y = noahGlowY - (gHf / 2.0f);
        gRect.w = gWf;
        gRect.h = gHf;
        SDL_SetTextureBlendMode(glowTex, SDL_BLENDMODE_ADD);
        SDL_RenderTexture(ren, glowTex, null, &gRect);
        SDL_SetTextureBlendMode(glowTex, SDL_BLENDMODE_BLEND);
    }
    // Draw glow for Jake if visible
    if (jakeGlowVisible && glowTex !is null) {
        int gw = texWidth(glowTex);
        int gh = texHeight(glowTex);
        SDL_FRect gRect;
        float gWf = cast(float) gw * jakeGlowScale;
        float gHf = cast(float) gh * jakeGlowScale;
        gRect.x = jakeGlowX - (gWf / 2.0f);
        gRect.y = jakeGlowY - (gHf / 2.0f);
        gRect.w = gWf;
        gRect.h = gHf;
        SDL_SetTextureBlendMode(glowTex, SDL_BLENDMODE_ADD);
        SDL_RenderTexture(ren, glowTex, null, &gRect);
        SDL_SetTextureBlendMode(glowTex, SDL_BLENDMODE_BLEND);
    }

    // Draw floating glowing texts (ShowFloatingText events)
    if (floatingTexts.length > 0) {
        foreach (ft; floatingTexts) {
            if (ft is null) continue;
            if (!ft.visible) continue;
            // position: use center origin
            float gx = ft.x - (ft.w / 2.0f);
            float gy = ft.y - (ft.h / 2.0f);
            SDL_FRect destRect = { gx, gy, cast(float) ft.w, cast(float) ft.h };
            // Pulse factor 0..1
            double p = 0.5 + 0.5 * sin(ft.phase + ft.elapsed * 4.0);
            if (ft.tex !is null) {
                // Halo: multiple additive draws with color tint
                SDL_SetTextureBlendMode(ft.tex, SDL_BLENDMODE_ADD);
                SDL_SetTextureColorMod(ft.tex, 255, 255, 255);
                ubyte haloAlpha = cast(ubyte) (80 + cast(int) (100.0 * p));
                SDL_SetTextureAlphaMod(ft.tex, haloAlpha);
                // Offsets for glow (arrays for x and y offsets)
                float[] offsetsX = [-3.0f, 3.0f, -3.0f, 3.0f];
                float[] offsetsY = [-3.0f, -3.0f, 3.0f, 3.0f];
                foreach (i, _; offsetsX) {
                    SDL_FRect tmp = destRect;
                    tmp.x += offsetsX[i]; tmp.y += offsetsY[i];
                    SDL_RenderTexture(ren, ft.tex, null, &tmp);
                }
                // Center draw
                SDL_SetTextureBlendMode(ft.tex, SDL_BLENDMODE_BLEND);
                SDL_SetTextureColorMod(ft.tex, 255, 255, 255);
                ubyte centerAlpha = cast(ubyte) (255);
                SDL_SetTextureAlphaMod(ft.tex, centerAlpha);
                SDL_RenderTexture(ren, ft.tex, null, &destRect);
                // restore texture modulation (white, full)
                SDL_SetTextureAlphaMod(ft.tex, 255);
                SDL_SetTextureColorMod(ft.tex, 255, 255, 255);
            } else {
                // fallback: draw a simple glowing rectangle
                SDL_SetRenderDrawBlendMode(ren, SDL_BLENDMODE_ADD);
                SDL_SetRenderDrawColor(ren, 255, 255, 255, cast(ubyte) (80 + cast(int) (100.0 * p)));
                SDL_RenderFillRect(ren, &destRect);
                SDL_SetRenderDrawBlendMode(ren, SDL_BLENDMODE_BLEND);
            }
        }
    }

    // Draw dialog textbox if active
    if (dialogVisible) {
        size_t visibleBytes = dialogVisibleBytes;
        if (visibleBytes > dialogText.length) visibleBytes = dialogText.length;
        string visible = dialogText[0 .. visibleBytes];
        renderBottomTextBoxImpl(ren, ttfAvailable, SCREEN_W, SCREEN_H, visible);
    }

    // Draw stat boxes if visible, two smaller symmetrical boxes at bottom
    if (statBoxesVisible) {
        float marginH = statBoxMarginH;
        float between = statBoxBetween;
        // Make boxes a bit narrower and taller so lines like "MP: 4/4" fit properly
        float boxExtraShrink = statBoxExtraShrink; // reduce width per box by this amount
        float boxW = ((cast(float) SCREEN_W - marginH * 2.0f - between) / 2.0f) - boxExtraShrink;
        float boxH = statBoxHeightFixed; // increased height so content doesn't overflow vertically
        float leftX = marginH;
        float rightX = cast(float) SCREEN_W - marginH - boxW;
        float y = cast(float) SCREEN_H - boxH - marginH;
        // Left box
        SDL_FRect leftRect = { leftX, y, boxW, boxH };
        SDL_SetRenderDrawColor(ren, 48, 48, 48, 230);
        SDL_RenderFillRect(ren, &leftRect);
        SDL_SetRenderDrawColor(ren, 180, 180, 180, 255);
        SDL_RenderRect(ren, &leftRect);
        // Right box
        SDL_FRect rightRect = { rightX, y, boxW, boxH };
        SDL_SetRenderDrawColor(ren, 48, 48, 48, 230);
        SDL_RenderFillRect(ren, &rightRect);
        SDL_SetRenderDrawColor(ren, 180, 180, 180, 255);
        SDL_RenderRect(ren, &rightRect);
        // Render contents
        float pad = statBoxPad;
        float availW = boxW - pad * 2.0f;
        float availH = boxH - pad * 2.0f;
        if (ttfAvailable && statBoxLeftTex !is null) {
            float drawW = cast(float) statBoxLeftW;
            float drawH = cast(float) statBoxLeftH;
            if (drawW > availW || drawH > availH) {
                double scale = cast(double) (availW / drawW);
                if (availH / drawH < scale) scale = availH / drawH;
                if (scale < 1.0) { drawW = cast(float)(drawW * scale); drawH = cast(float)(drawH * scale); }
            }
            SDL_FRect texRect = { leftX + pad, y + pad, drawW, drawH };
            SDL_RenderTexture(ren, statBoxLeftTex, null, &texRect);
        } else {
            // fallback: draw simple text placeholders using rectangles for codepoints
            float charW = 10.0f; float charH = 18.0f; float tx = leftX + pad; float ty = y + pad;
            auto codepoints = toUTF32(statBoxLeftText);
            foreach (dchar ch; codepoints) {
                if (tx + charW > leftX + boxW - pad) { tx = leftX + pad; ty += charH + 4.0f; }
                SDL_FRect cr = { tx, ty, charW, charH };
                SDL_SetRenderDrawColor(ren, 255, 255, 255, 255);
                SDL_RenderFillRect(ren, &cr);
                SDL_SetRenderDrawColor(ren, 48, 48, 48, 255);
                SDL_RenderRect(ren, &cr);
                tx += charW + 6.0f;
            }
        }
        if (ttfAvailable && statBoxRightTex !is null) {
            float drawW = cast(float) statBoxRightW;
            float drawH = cast(float) statBoxRightH;
            if (drawW > availW || drawH > availH) {
                double scale = cast(double) (availW / drawW);
                if (availH / drawH < scale) scale = availH / drawH;
                if (scale < 1.0) { drawW = cast(float)(drawW * scale); drawH = cast(float)(drawH * scale); }
            }
            SDL_FRect texRect = { rightX + pad, y + pad, drawW, drawH };
            SDL_RenderTexture(ren, statBoxRightTex, null, &texRect);
        } else {
            float charW = 10.0f; float charH = 18.0f; float tx = rightX + pad; float ty = y + pad;
            auto codepoints = toUTF32(statBoxRightText);
            foreach (dchar ch; codepoints) {
                if (tx + charW > rightX + boxW - pad) { tx = rightX + pad; ty += charH + 4.0f; }
                SDL_FRect cr = { tx, ty, charW, charH };
                SDL_SetRenderDrawColor(ren, 255, 255, 255, 255);
                SDL_RenderFillRect(ren, &cr);
                SDL_SetRenderDrawColor(ren, 48, 48, 48, 255);
                SDL_RenderRect(ren, &cr);
                tx += charW + 6.0f;
            }
        }
    }

    if (screenFadeAlpha > 0.0f) {
        SDL_FRect overlayRect = { 0.0f, 0.0f, cast(float) SCREEN_W, cast(float) SCREEN_H };
    SDL_SetRenderDrawColor(ren, 0, 0, 0, cast(ubyte) screenFadeAlpha);
        SDL_RenderFillRect(ren, &overlayRect);
    }
    SDL_RenderPresent(ren);
    }

    return 0;
}