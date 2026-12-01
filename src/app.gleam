//// Animator -- an application for program-generated drawings.

import builtins
import data
import drawing
import editor
import errors
import gleam/float
import gleam/int
import gleam/list
import gleam/result
import lustre
import lustre/attribute as attr
import lustre/effect.{type Effect}
import lustre/element.{type Element}
import lustre/element/html
import lustre/event
import parser
import render.{type Bands, Bands}
import shape.{type Path}

/// Your app's public address, once you've deployed it in Problem 13, such as
/// "https://your-username.github.io/animator/".
pub const public_url = "https://alierenakca112-sketch.github.io/animator/"

/// Set to True if you would like your app's URL included in the course gallery.
pub const include_app_in_gallery = False

/// A link to your video from Problem 14, which anyone with the link can watch.
pub const video_url = "https://drive.google.com/file/d/1Dx36uqp4V2ZfFrsvccG_GcU1VyWSCozX/view"

/// Set to True if you would like your video included in the course gallery.
pub const include_video_in_gallery = True

// A new drawing starts empty, so the canvas is blank until the user writes paths.
const blank_source = "fn draw(shape_slider: Int) -> List(Path) {\n  []\n}\n"

// Deck colours. Paths carry no colour of their own. A is cream and B is
// electric blue, so a mix of the two decks stays readable on the black canvas.
const deck_a_color = "#f4ead8"

const deck_b_color = "#3ec6ff"

// shape_slider is the Int passed to draw. The editor reference documents [0, 100].
const shape_min = 0

const shape_max = 100

const shape_initial = 50

// Speed is a multiple of normal. The left end is negative (play backward) and
// the right end is above 1. 1.0 is the renderer's normal rate, where it starts.
const speed_min = -2.0

const speed_max = 3.0

const speed_initial = 1.0

// ── Model ──────────────────────────────────────────────────────────────────────

pub type Model {
  Model(
    // The code in the editor, which is the open drawing's source.
    source: String,
    // Saved drawings. The open one's source is `source`.
    drawings: List(data.Drawing),
    open_name: String,
    // Whether the code editor is shown.
    code_open: Bool,
    output: String,
    // The Int currently passed to draw.
    shape_slider: Int,
    // Chosen playback rate. Pause does not overwrite this: the canvas is held
    // at 0, and Start puts this rate back.
    speed: Float,
    paused: Bool,
    // The slider panel starts open so the test ids are on the inputs.
    controls_open: Bool,
    // Deck B's drawing. Deck A is the open drawing (`open_name` / `source`).
    deck_b_name: String,
    deck_b_paused: Bool,
    deck_b_output: String,
    // 0 shows deck A, 1 shows deck B, and the middle mixes them.
    crossfade: Float,
    // Channel faders, 0 to 1. Each one scales that deck's opacity and thickness.
    channel_a: Float,
    channel_b: Float,
    // Pitch, in percent, around the master tempo. Clamped to ±8.
    pitch_a: Float,
    pitch_b: Float,
    // EQ gains, centered on 0. Applied when paths become render paths.
    eq_a: Bands,
    eq_b: Bands,
    // Headphone cue. "" follows the crossfader. "a" or "b" solos that deck.
    phones: String,
  )
}

pub type Msg {
  SetCode(String)
  SetShape(String)
  SetSpeed(String)
  SelectDrawing(String)
  Start
  Pause
  Reset

  // Layout controls
  ToggleCode
  ToggleControls
  // Deck B transport. Deck A's buttons are Start, Pause, and Reset.
  DeckBPlay
  DeckBPause
  DeckBCue
  LoadDeckB(String)
  SetCrossfade(String)
  // Master play resumes both decks together, without rewinding either one.
  MasterPlay
  SetChannelA(String)
  SetChannelB(String)
  SetPitchA(String)
  SetPitchB(String)
  SetLowA(String)
  SetMidA(String)
  SetHighA(String)
  SetLowB(String)
  SetMidB(String)
  SetHighB(String)
  // Jump one deck to a fraction of its own timeline (0, 0.25, 0.5, 0.75).
  Cue(String, Float)
  // Headphone cue. Solos that deck until the same button turns it off.
  TogglePhones(String)
  // Copy deck A's pitch onto deck B.
  SyncPitch
}

type Band {
  Low
  Mid
  High
}

// ── Init ───────────────────────────────────────────────────────────────────────

pub fn init(_flags: Nil) -> #(Model, Effect(Msg)) {
  let library = data.load()
  let source = data.open_source(library)
  let deck_b = next_drawing(library.drawings, library.open)
  #(
    Model(
      source: source,
      drawings: library.drawings,
      open_name: library.open,
      code_open: True,
      output: "",
      shape_slider: shape_initial,
      speed: speed_initial,
      paused: False,
      controls_open: True,
      deck_b_name: deck_b.name,
      deck_b_paused: False,
      deck_b_output: "",
      crossfade: 0.0,
      channel_a: 1.0,
      channel_b: 1.0,
      pitch_a: 0.0,
      pitch_b: 0.0,
      eq_a: Bands(0.0, 0.0, 0.0),
      eq_b: Bands(0.0, 0.0, 0.0),
      phones: "",
    ),
    // Mounting does not run the drawing. SetCode does, and saves the library.
    effect.batch([
      editor.mount(source, SetCode),
      effect.from(fn(dispatch) { dispatch(SetCode(source)) }),
    ]),
  )
}

// Parse and evaluate a draw function at the given shape-slider value, returning
// the rendered paths on success, or a human-readable message on failure.
fn run_source(shape_slider: Int, source: String) -> Result(List(Path), String) {
  case parser.parse_program(source, builtins.global_frame()) {
    Error(msg) -> Error(msg)
    Ok(program) ->
      drawing.try_draw(shape_slider, program)
      // Convert Error(EvalError) to Error(String) with a useful error message.
      |> result.map_error(errors.error_message)
  }
}

// ── Update ─────────────────────────────────────────────────────────────────────

pub fn update(model: Model, msg: Msg) -> #(Model, Effect(Msg)) {
  case msg {
    ToggleCode -> #(Model(..model, code_open: !model.code_open), effect.none())

    ToggleControls -> #(
      Model(..model, controls_open: !model.controls_open),
      effect.none(),
    )

    // Resume deck A at its pitched rate. The clock stays where it is; Reset is
    // what sends a finished drawing back to the start.
    Start -> {
      let model = Model(..model, paused: False)
      #(model, play_decks(model, "a"))
    }

    // Hold deck A at speed 0 and keep the slider's rate, and this deck's pitch,
    // for Start.
    Pause -> #(
      Model(..model, paused: True),
      effect.from(fn(_) { render.set_deck_speed("a", 0.0) }),
    )

    // Play the current drawing again from an empty canvas, at the chosen rate.
    Reset -> present(Model(..model, paused: False), True, False)

    // After each keystroke, save the text even when it does not parse, then
    // replace the drawing. A successful edit restarts from the clock's start.
    // The current speed is left alone.
    SetCode(text) -> {
      let drawings = write_source(model.drawings, model.open_name, text)
      data.save(data.Library(open: model.open_name, drawings: drawings))
      // Deck B restarts only when it is showing this same drawing.
      let restart_b = model.deck_b_name == model.open_name
      redraw(Model(..model, drawings: drawings), text, True, restart_b)
    }

    // "" is the "new drawing" option. A cancelled prompt leaves the library
    // alone. Any other choice opens that drawing in the editor.
    SelectDrawing(value) ->
      case value {
        "" ->
          case data.prompt_drawing_name() {
            "" -> #(
              model,
              effect.from(fn(_) { data.sync_open_select(model.open_name) }),
            )
            name -> add_drawing(model, name)
          }
        name -> open_named(model, name)
      }

    // A new shape_slider value. Deck A is the open drawing, so the new paths
    // replace it and the playhead goes back to the start. Deck B keeps its clock.
    SetShape(text) ->
      case int.parse(text) {
        Error(_) -> #(model, effect.none())
        Ok(n) ->
          redraw(Model(..model, shape_slider: n), model.source, True, False)
      }

    // Playback rate only. The drawings and the clocks stay as they are.
    // Deck A's hold is cleared, matching the old speed slider. Deck B keeps a
    // pause, and otherwise follows the same tempo.
    SetSpeed(text) ->
      case parse_rate(text) {
        Error(_) -> #(model, effect.none())
        Ok(rate) -> {
          let rate = float.to_precision(rate, 1)
          let model = Model(..model, speed: rate, paused: False)
          #(model, apply_rates(model))
        }
      }

    DeckBPlay -> {
      let model = Model(..model, deck_b_paused: False)
      #(model, play_decks(model, "b"))
    }

    DeckBPause -> #(
      Model(..model, deck_b_paused: True),
      effect.from(fn(_) { render.set_deck_speed("b", 0.0) }),
    )

    // Cue is deck B's reset: back to an empty canvas, then play at the tempo.
    DeckBCue -> present(Model(..model, deck_b_paused: False), False, True)

    LoadDeckB(name) ->
      case list.find(model.drawings, fn(drawing) { drawing.name == name }) {
        Error(_) -> #(model, effect.none())
        Ok(_) ->
          present(
            Model(..model, deck_b_name: name, deck_b_paused: False),
            False,
            True,
          )
      }

    SetCrossfade(text) ->
      case parse_rate(text) {
        Error(_) -> #(model, effect.none())
        Ok(amount) -> {
          let amount = clamp_unit(amount)
          #(
            Model(..model, crossfade: amount),
            effect.from(fn(_) { render.set_crossfade(amount) }),
          )
        }
      }

    MasterPlay -> {
      let model = Model(..model, paused: False, deck_b_paused: False)
      #(model, play_decks(model, ""))
    }

    SetChannelA(text) -> set_channel(model, "a", text)
    SetChannelB(text) -> set_channel(model, "b", text)
    SetPitchA(text) -> set_pitch(model, "a", text)
    SetPitchB(text) -> set_pitch(model, "b", text)
    SetLowA(text) -> set_eq(model, "a", Low, text)
    SetMidA(text) -> set_eq(model, "a", Mid, text)
    SetHighA(text) -> set_eq(model, "a", High, text)
    SetLowB(text) -> set_eq(model, "b", Low, text)
    SetMidB(text) -> set_eq(model, "b", Mid, text)
    SetHighB(text) -> set_eq(model, "b", High, text)

    // A cue pad jumps that deck's clock. It does not rewind the other deck and
    // it does not change whether this deck is paused. The marks are the same
    // ones the beat grid draws: 0, 25, 50, and 75 percent.
    Cue(id, fraction) -> #(
      model,
      effect.from(fn(_) { render.seek_deck(id, fraction) }),
    )

    TogglePhones(id) -> {
      let phones = case model.phones == id {
        True -> ""
        False -> id
      }
      #(
        Model(..model, phones: phones),
        effect.from(fn(_) { render.set_phones(phones) }),
      )
    }

    // Beat-match: B takes A's pitch, and its bar lines up with A's. The master
    // tempo is already shared, so matching the nudge matches the loop speed.
    SyncPitch -> {
      let model = Model(..model, pitch_b: model.pitch_a)
      #(
        model,
        effect.batch([
          apply_rates(model),
          effect.from(fn(_) { render.align_deck_phase() }),
        ]),
      )
    }
  }
}

// A range input reports whole steps as "2" or "-2", which float.parse rejects.
// Those are still speeds. Values with a decimal point parse as floats.
fn parse_rate(text: String) -> Result(Float, Nil) {
  case float.parse(text) {
    Ok(rate) -> Ok(rate)
    Error(_) -> result.map(int.parse(text), int.to_float)
  }
}

fn write_source(
  drawings: List(data.Drawing),
  name: String,
  source: String,
) -> List(data.Drawing) {
  case list.any(drawings, fn(drawing) { drawing.name == name }) {
    True ->
      list.map(drawings, fn(drawing) {
        case drawing.name == name {
          True -> data.Drawing(name: name, source: source)
          False -> drawing
        }
      })
    False -> list.append(drawings, [data.Drawing(name: name, source: source)])
  }
}

fn add_drawing(model: Model, name: String) -> #(Model, Effect(Msg)) {
  case list.find(model.drawings, fn(drawing) { drawing.name == name }) {
    Ok(_) -> open_named(model, name)
    Error(_) -> {
      let drawings =
        list.append(model.drawings, [
          data.Drawing(name: name, source: blank_source),
        ])
      open_drawing(Model(..model, drawings: drawings), name, blank_source)
    }
  }
}

fn open_named(model: Model, name: String) -> #(Model, Effect(Msg)) {
  case list.find(model.drawings, fn(drawing) { drawing.name == name }) {
    Ok(drawing) -> open_drawing(model, drawing.name, drawing.source)
    Error(_) -> #(model, effect.none())
  }
}

// Remember which drawing is open, show its source in the editor, and run it.
// mount does not animate; SetCode does.
fn open_drawing(
  model: Model,
  name: String,
  source: String,
) -> #(Model, Effect(Msg)) {
  let model = Model(..model, open_name: name, source: source)
  data.save(data.Library(open: name, drawings: model.drawings))
  #(
    model,
    effect.batch([
      editor.mount(source, SetCode),
      effect.from(fn(dispatch) { dispatch(SetCode(source)) }),
    ]),
  )
}

// Evaluate both decks at the model's shape_slider. A restart flag sends that
// deck back to an empty canvas; the other deck's clock is kept.
fn redraw(
  model: Model,
  source: String,
  restart_a: Bool,
  restart_b: Bool,
) -> #(Model, Effect(Msg)) {
  present(Model(..model, source: source), restart_a, restart_b)
}

fn present(
  model: Model,
  restart_a: Bool,
  restart_b: Bool,
) -> #(Model, Effect(Msg)) {
  let #(output, a_paths) = case run_source(model.shape_slider, model.source) {
    Ok(paths) -> #("", paths)
    Error(msg) -> #(msg, [])
  }
  let b_source = source_named(model.drawings, model.deck_b_name)
  let #(b_output, b_paths) = case run_source(model.shape_slider, b_source) {
    Ok(paths) -> #("", paths)
    Error(msg) -> #(msg, [])
  }
  let model = Model(..model, output: output, deck_b_output: b_output)
  #(model, push_decks(model, a_paths, b_paths, restart_a, restart_b))
}

// ── View ──────────────────────────────────────────────────────────────────
//
// Two side-by-side panes: the code editor on the left and its rendered output on
// the right. The code column can be hidden to expand the right pane.

pub fn view(model: Model) -> Element(Msg) {
  let app_class = case model.code_open {
    True -> "app"
    False -> "app code-hidden"
  }
  // The code column still exists even when hidden (CSS collapses it) so the
  // mounted CodeMirror editor keeps its state across show/hide.
  html.div([attr.class(app_class)], [
    html.div([attr.class("code-col")], [
      editor.view_panel(ToggleCode),
    ]),
    view_anim(model),
  ])
}

fn source_named(drawings: List(data.Drawing), name: String) -> String {
  case list.find(drawings, fn(drawing) { drawing.name == name }) {
    Ok(drawing) -> drawing.source
    Error(_) -> blank_source
  }
}

// The drawing after `name`, wrapping to the first. Deck B starts here.
fn next_drawing(drawings: List(data.Drawing), name: String) -> data.Drawing {
  case after_named(drawings, name) {
    [next, ..] -> next
    [] ->
      case drawings {
        [first, ..] -> first
        [] -> data.Drawing(name: "", source: blank_source)
      }
  }
}

fn after_named(
  drawings: List(data.Drawing),
  name: String,
) -> List(data.Drawing) {
  case drawings {
    [] -> []
    [drawing, ..rest] ->
      case drawing.name == name {
        True -> rest
        False -> after_named(rest, name)
      }
  }
}

// Install both decks. set_deck keeps each clock, so a restart flag has to
// clear that deck afterwards. A paused deck stays at speed 0. EQ is baked into
// the render paths; the channel faders are applied by the canvas on top.
fn push_decks(
  model: Model,
  a_paths: List(Path),
  b_paths: List(Path),
  restart_a: Bool,
  restart_b: Bool,
) -> Effect(Msg) {
  let a_rendered = render.render_deck(a_paths, deck_a_color, model.eq_a)
  let b_rendered = render.render_deck(b_paths, deck_b_color, model.eq_b)
  let rate_a = deck_rate(model.speed, model.pitch_a, model.paused)
  let rate_b = deck_rate(model.speed, model.pitch_b, model.deck_b_paused)
  let gain_a = model.channel_a
  let gain_b = model.channel_b
  let crossfade = model.crossfade
  let phones = model.phones
  let shape = model.shape_slider
  let low_a = model.eq_a.low
  let mid_a = model.eq_a.mid
  let high_a = model.eq_a.high
  let low_b = model.eq_b.low
  let mid_b = model.eq_b.mid
  let high_b = model.eq_b.high
  effect.from(fn(_) {
    render.set_shape_tone(shape)
    render.set_deck_bands("a", low_a, mid_a, high_a)
    render.set_deck_bands("b", low_b, mid_b, high_b)
    render.set_deck("a", a_rendered)
    render.set_deck("b", b_rendered)
    render.set_deck_gain("a", gain_a)
    render.set_deck_gain("b", gain_b)
    render.set_crossfade(crossfade)
    render.set_phones(phones)
    case restart_a {
      True -> render.reset_deck("a")
      False -> Nil
    }
    case restart_b {
      True -> render.reset_deck("b")
      False -> Nil
    }
    render.set_deck_speed("a", rate_a)
    render.set_deck_speed("b", rate_b)
  })
}

// Play is the gesture that starts audio. `which` is "a", "b", or "" for both.
// A finished deck is cued back to the start inside that call, so the tone and
// the drawing begin together. A deck paused mid-way is left where it is.
fn play_decks(model: Model, which: String) -> Effect(Msg) {
  let rates = apply_rates(model)
  effect.batch([
    effect.from(fn(_) { render.unlock_audio(which) }),
    rates,
  ])
}

// Master tempo, with each deck's pitch folded in. A paused deck stays at 0 so
// a tempo or pitch change does not unpause the other deck.
fn apply_rates(model: Model) -> Effect(Msg) {
  let rate_a = deck_rate(model.speed, model.pitch_a, model.paused)
  let rate_b = deck_rate(model.speed, model.pitch_b, model.deck_b_paused)
  effect.from(fn(_) {
    render.set_deck_speed("a", rate_a)
    render.set_deck_speed("b", rate_b)
  })
}

// pitch is a percent. +8 at master 1.0 plays at 1.08. The master itself still
// runs from a negative rate to a rate above 1.
fn deck_rate(speed: Float, pitch: Float, paused: Bool) -> Float {
  case paused {
    True -> 0.0
    False -> speed *. { 1.0 +. pitch /. 100.0 }
  }
}

fn set_channel(
  model: Model,
  which: String,
  text: String,
) -> #(Model, Effect(Msg)) {
  case parse_rate(text) {
    Error(_) -> #(model, effect.none())
    Ok(gain) -> {
      let gain = clamp_unit(gain)
      let model = case which {
        "b" -> Model(..model, channel_b: gain)
        _ -> Model(..model, channel_a: gain)
      }
      #(model, effect.from(fn(_) { render.set_deck_gain(which, gain) }))
    }
  }
}

fn set_pitch(
  model: Model,
  which: String,
  text: String,
) -> #(Model, Effect(Msg)) {
  case parse_rate(text) {
    Error(_) -> #(model, effect.none())
    Ok(pitch) -> {
      let pitch = float.clamp(pitch, min: -8.0, max: 8.0)
      let model = case which {
        "b" -> Model(..model, pitch_b: pitch)
        _ -> Model(..model, pitch_a: pitch)
      }
      #(model, apply_rates(model))
    }
  }
}

// EQ changes the render paths, so both decks are pushed again. Clocks stay
// where they are: a boost should not cue the deck.
fn set_eq(
  model: Model,
  which: String,
  band: Band,
  text: String,
) -> #(Model, Effect(Msg)) {
  case parse_rate(text) {
    Error(_) -> #(model, effect.none())
    Ok(value) -> {
      let value = float.clamp(value, min: -1.0, max: 1.0)
      let model = case which {
        "b" -> Model(..model, eq_b: set_band(model.eq_b, band, value))
        _ -> Model(..model, eq_a: set_band(model.eq_a, band, value))
      }
      present(model, False, False)
    }
  }
}

fn set_band(bands: Bands, band: Band, value: Float) -> Bands {
  case band {
    Low -> Bands(..bands, low: value)
    Mid -> Bands(..bands, mid: value)
    High -> Bands(..bands, high: value)
  }
}

fn clamp_unit(amount: Float) -> Float {
  case amount <. 0.0 {
    True -> 0.0
    False ->
      case amount >. 1.0 {
        True -> 1.0
        False -> amount
      }
  }
}

fn view_anim(model: Model) -> Element(Msg) {
  html.div([attr.class("canvas-area")], [
    view_reveal_code(model),
    html.div([attr.class("picture")], [
      html.div([attr.class("canvas-stage")], [
        html.canvas([attr.id("animation-canvas"), attr.class("canvas")]),
        view_error(model),
      ]),
      view_beat_grid(),
    ]),
    view_deck(model),
  ])
}

fn view_beat_grid() -> Element(Msg) {
  html.div([attr.id("beat-grid"), attr.class("beat-grid")], [
    html.div([attr.class("beat-track")], [
      beat_mark("0", "0"),
      beat_mark("25", "0.25"),
      beat_mark("50", "0.5"),
      beat_mark("75", "0.75"),
      beat_mark("100", "1"),
      html.span([attr.id("playhead-a"), attr.class("playhead is-a")], []),
      html.span([attr.id("playhead-b"), attr.class("playhead is-b")], []),
    ]),
  ])
}

fn beat_mark(label: String, at: String) -> Element(Msg) {
  html.span(
    [
      attr.class("beat-mark"),
      attr.attribute("data-at", at),
      attr.attribute("style", "left: " <> percent_at(at)),
    ],
    [html.span([attr.class("beat-label")], [html.text(label)])],
  )
}

fn percent_at(at: String) -> String {
  case at {
    "0" -> "0%"
    "0.25" -> "25%"
    "0.5" -> "50%"
    "0.75" -> "75%"
    _ -> "100%"
  }
}

// The deck is the same surface as the canvas above it. The drawing is the
// track: deck A is the open drawing, deck B is the other one. Collapsing hides
// the mixer and leaves the shape slider, the tempo slider, and the drawing
// menu in the page.
fn view_deck(model: Model) -> Element(Msg) {
  let class = case model.controls_open {
    True -> "deck"
    False -> "deck deck-collapsed"
  }
  let mark = case model.controls_open {
    True -> "▾"
    False -> "▸"
  }
  let title = case model.controls_open {
    True -> "Hide controls"
    False -> "Show controls"
  }
  let master_on = !model.paused && !model.deck_b_paused
  html.div([attr.class(class)], [
    html.div([attr.class("deck-bar")], [
      html.p([attr.class("booth-line")], [
        html.text("The drawing is the track."),
      ]),
      view_drawing_select(model),
      html.div([attr.class("master")], [
        html.span([attr.class("master-name")], [html.text("Master")]),
        transport_button(
          "Play",
          "master-play",
          master_on,
          MasterPlay,
          "Start both drawings and both loops",
        ),
      ]),
      html.button(
        [
          attr.class("icon-btn"),
          attr.type_("button"),
          attr.attribute("title", title),
          event.on_click(ToggleControls),
        ],
        [html.text(mark)],
      ),
    ]),
    html.div([attr.class("deck-body")], [
      html.div([attr.class("program")], [
        slider(
          "Shape",
          "SHAPE — bass pitch and drawing size",
          "SHAPE — bass pitch and drawing size",
          int.to_string(model.shape_slider),
          int.to_string(shape_min),
          int.to_string(shape_max),
          "1",
          "shape-slider",
          fill_percent(
            int.to_float(model.shape_slider),
            int.to_float(shape_min),
            int.to_float(shape_max),
          ),
          SetShape,
        ),
        slider(
          "Tempo",
          "TEMPO — loop speed and animation speed",
          "TEMPO — loop speed and animation speed",
          float.to_string(model.speed),
          float.to_string(speed_min),
          float.to_string(speed_max),
          "0.1",
          "speed-slider",
          fill_percent(model.speed, speed_min, speed_max),
          SetSpeed,
        ),
      ]),
      html.div([attr.class("mixer")], [
        html.div([attr.class("channels")], [
          view_channel(
            "a",
            !model.paused,
            Start,
            Pause,
            model.phones == "a",
            model.pitch_a,
            SetPitchA,
            model.eq_a,
            SetLowA,
            SetMidA,
            SetHighA,
            model.channel_a,
            SetChannelA,
            "deck-meter-a",
            "Open drawing",
            html.span([attr.class("channel-name")], [
              html.text(model.open_name),
            ]),
            "",
            False,
          ),
          view_channel(
            "b",
            !model.deck_b_paused,
            DeckBPlay,
            DeckBPause,
            model.phones == "b",
            model.pitch_b,
            SetPitchB,
            model.eq_b,
            SetLowB,
            SetMidB,
            SetHighB,
            model.channel_b,
            SetChannelB,
            "deck-meter-b",
            "Other deck",
            view_deck_b_select(model),
            model.deck_b_output,
            True,
          ),
        ]),
        html.div([attr.class("mix")], [
            html.span([attr.class("mix-name")], [html.text("Mix")]),
          html.label(
            [
              attr.class("crossfade"),
              attr.attribute(
                "title",
                "Crossfader: left is deck A, right is deck B, for volume and for strokes",
              ),
            ],
            [
              html.span([attr.class("xf-mark xf-a")], [html.text("A")]),
              html.input([
                attr.class("xf-range"),
                attr.type_("range"),
                attr.min("0"),
                attr.max("1"),
                attr.step("0.01"),
                attr.value(float.to_string(model.crossfade)),
                event.on_input(SetCrossfade),
                event.on_change(SetCrossfade),
              ]),
              html.span([attr.class("xf-mark xf-b")], [html.text("B")]),
            ],
          ),
          html.span([attr.class("control-line")], [
            html.text("MIX — which deck you hear and see"),
          ]),
        ]),
      ]),
    ]),
  ])
}

fn view_channel(
  id: String,
  playing: Bool,
  on_play: Msg,
  on_pause: Msg,
  cue_on: Bool,
  pitch: Float,
  on_pitch: fn(String) -> Msg,
  bands: Bands,
  on_low: fn(String) -> Msg,
  on_mid: fn(String) -> Msg,
  on_high: fn(String) -> Msg,
  gain: Float,
  on_gain: fn(String) -> Msg,
  meter_id: String,
  role: String,
  name: Element(Msg),
  error: String,
  show_sync: Bool,
) -> Element(Msg) {
  let mark = case id {
    "b" -> "channel-mark is-b"
    _ -> "channel-mark"
  }
  let class = case id {
    "b" -> "channel is-b"
    _ -> "channel is-a"
  }
  let letter = case id {
    "b" -> "B"
    _ -> "A"
  }
  html.section([attr.class(class)], [
    html.div([attr.class("channel-head")], [
      html.span([attr.class(mark)], [html.text(letter)]),
      html.div([attr.class("channel-id")], [
        html.span([attr.class("channel-role")], [html.text(role)]),
        name,
      ]),
    ]),
    html.div([attr.class("transport")], [
      transport_button(
        "Play",
        "is-start",
        playing,
        on_play,
        "Play this drawing and its loop",
      ),
      transport_button(
        "Pause",
        "is-pause",
        !playing,
        on_pause,
        "Hold this drawing and silence its loop",
      ),
      transport_button(
        "Cue",
        "is-cue",
        cue_on,
        TogglePhones(id),
        "CUE — solo this loop and drawing",
      ),
    ]),
    html.span([attr.class("control-line")], [
      html.text("CUE — solo this loop and drawing"),
    ]),
    html.div([attr.class("pads")], [
      cue_pad(id, "0", 0.0),
      cue_pad(id, "25", 0.25),
      cue_pad(id, "50", 0.5),
      cue_pad(id, "75", 0.75),
      cue_pad(id, "100", 1.0),
    ]),
    html.span([attr.class("control-line")], [
      html.text("PADS — jump the loop and the drawing"),
    ]),
    html.div([attr.class("pitch-row")], [
      pitch_slider(pitch, on_pitch),
      case show_sync {
        True ->
          html.button(
            [
              attr.class("transport-btn sync-btn"),
              attr.type_("button"),
              attr.attribute("title", "SYNC — match A's tempo and pitch"),
              event.on_click(SyncPitch),
            ],
            [
              html.text("Sync"),
              html.span([attr.class("control-line")], [
                html.text("SYNC — match A's tempo and pitch"),
              ]),
            ],
          )
        False -> element.none()
      },
    ]),
    html.div([attr.class("strip")], [
      html.div([attr.class("eq")], [
        eq_band(
          "Low",
          "LOW — bass and thick strokes",
          "LOW — bass and thick strokes",
          bands.low,
          on_low,
        ),
        eq_band(
          "Mid",
          "MID — stab and stroke body",
          "MID — stab and stroke body",
          bands.mid,
          on_mid,
        ),
        eq_band(
          "High",
          "HIGH — hats and bright strokes",
          "HIGH — hats and bright strokes",
          bands.high,
          on_high,
        ),
      ]),
      html.div([attr.class("channel-strip")], [
        html.div([attr.id(meter_id), attr.class("meter")], [
          html.div([attr.class("meter-fill")], []),
        ]),
        html.label(
          [
            attr.class("fader"),
            attr.attribute(
              "title",
              "Level is this deck's volume and the weight of its strokes",
            ),
          ],
          [
            v_range(gain, "0", "1", "0.01", "fader-range", on_gain),
            html.span([attr.class("fader-read")], [
              html.text(int.to_string(float.round(gain *. 100.0))),
            ]),
            html.span([attr.class("fader-name")], [html.text("Level")]),
            html.span([attr.class("control-line")], [
              html.text("LEVEL — volume and stroke weight"),
            ]),
          ],
        ),
      ]),
    ]),
    view_channel_error(error),
  ])
}

fn cue_pad(id: String, label: String, fraction: Float) -> Element(Msg) {
  html.button(
    [
      attr.class("pad"),
      attr.type_("button"),
      attr.attribute(
        "title",
        "PADS — jump the loop and the drawing to " <> label <> "%",
      ),
      event.on_click(Cue(id, fraction)),
    ],
    [html.text(label)],
  )
}

fn pitch_slider(pitch: Float, on_input: fn(String) -> Msg) -> Element(Msg) {
  html.label(
    [
      attr.class("pitch"),
      attr.attribute("title", "PITCH — nudge this loop and the drawing"),
    ],
    [
    html.span([attr.class("pitch-name")], [html.text("Pitch")]),
    html.span([attr.class("pitch-value")], [html.text(signed_percent(pitch))]),
    html.input([
      attr.class("pitch-range"),
      attr.type_("range"),
      attr.min("-8"),
      attr.max("8"),
      attr.step("0.1"),
      attr.value(float.to_string(pitch)),
      event.on_input(on_input),
      event.on_change(on_input),
    ]),
    html.span([attr.class("control-line")], [
      html.text("PITCH — nudge this loop and the drawing"),
    ]),
  ])
}

fn eq_band(
  label: String,
  hint: String,
  title: String,
  value: Float,
  on_input: fn(String) -> Msg,
) -> Element(Msg) {
  html.label(
    [attr.class("eq-band"), attr.attribute("title", title)],
    [
    html.span([attr.class("eq-name")], [html.text(label)]),
    v_range(value, "-1", "1", "0.01", "eq-range", on_input),
    html.span([attr.class("eq-value")], [html.text(signed_tenth(value))]),
    html.span([attr.class("control-line")], [html.text(hint)]),
  ])
}

fn v_range(
  value: Float,
  min: String,
  max: String,
  step: String,
  class: String,
  on_input: fn(String) -> Msg,
) -> Element(Msg) {
  html.input([
    attr.class("v-range " <> class),
    attr.type_("range"),
    attr.min(min),
    attr.max(max),
    attr.step(step),
    attr.value(float.to_string(value)),
    attr.attribute("orient", "vertical"),
    event.on_input(on_input),
    event.on_change(on_input),
  ])
}

fn signed_percent(value: Float) -> String {
  signed_tenth(value) <> "%"
}

fn signed_tenth(value: Float) -> String {
  let value = float.to_precision(value, 1)
  let text = float.to_string(value)
  case value >=. 0.0 {
    True -> "+" <> text
    False -> text
  }
}

fn view_channel_error(message: String) -> Element(Msg) {
  case message {
    "" -> element.none()
    message -> html.pre([attr.class("deck-error")], [html.text(message)])
  }
}

fn view_deck_b_select(model: Model) -> Element(Msg) {
  html.select(
    [
      attr.class("drawing-select deck-select"),
      attr.value(model.deck_b_name),
      event.on_change(LoadDeckB),
    ],
    list.map(model.drawings, fn(drawing) {
      let attrs = case drawing.name == model.deck_b_name {
        True -> [attr.value(drawing.name), attr.selected(True)]
        False -> [attr.value(drawing.name)]
      }
      html.option(attrs, drawing.name)
    }),
  )
}

fn view_drawing_select(model: Model) -> Element(Msg) {
  html.select(
    [
      attr.class("drawing-select"),
      attr.attribute("data-test-id", "drawing-select"),
      attr.value(model.open_name),
      event.on_change(SelectDrawing),
    ],
    list.append(
      list.map(model.drawings, fn(drawing) {
        let attrs = case drawing.name == model.open_name {
          True -> [attr.value(drawing.name), attr.selected(True)]
          False -> [attr.value(drawing.name)]
        }
        html.option(attrs, drawing.name)
      }),
      [html.option([attr.value("")], "New drawing")],
    ),
  )
}

fn transport_button(
  label: String,
  kind: String,
  active: Bool,
  msg: Msg,
  title: String,
) -> Element(Msg) {
  let class = case active {
    True -> "transport-btn " <> kind <> " is-active"
    False -> "transport-btn " <> kind
  }
  html.button(
    [
      attr.class(class),
      attr.type_("button"),
      attr.attribute("title", title),
      event.on_click(msg),
    ],
    [html.text(label)],
  )
}

// Share of the track the knob has travelled, for the filled portion.
fn fill_percent(value: Float, low: Float, high: Float) -> String {
  let span = high -. low
  let ratio = case span == 0.0 {
    True -> 0.0
    False -> { value -. low } /. span
  }
  let ratio = case ratio <. 0.0 {
    True -> 0.0
    False ->
      case ratio >. 1.0 {
        True -> 1.0
        False -> ratio
      }
  }
  int.to_string(float.round(ratio *. 100.0)) <> "%"
}

fn slider(
  name: String,
  hint: String,
  title: String,
  value: String,
  min: String,
  max: String,
  step: String,
  test_id: String,
  fill: String,
  on_input: fn(String) -> Msg,
) -> Element(Msg) {
  html.label(
    [attr.class("control"), attr.attribute("title", title)],
    [
    html.span([attr.class("control-name")], [html.text(name)]),
    html.span([attr.class("control-value")], [html.text(value)]),
    html.input([
      attr.type_("range"),
      attr.min(min),
      attr.max(max),
      attr.step(step),
      attr.value(value),
      attr.attribute("data-test-id", test_id),
      attr.attribute("style", "--fill: " <> fill),
      event.on_input(on_input),
      event.on_change(on_input),
    ]),
    html.span([attr.class("control-line")], [html.text(hint)]),
  ])
}

// Shown when the latest edit failed. A successful drawing leaves this blank.
fn view_error(model: Model) -> Element(Msg) {
  case model.output {
    "" -> element.none()
    message -> html.pre([attr.class("output")], [html.text(message)])
  }
}

// The button that brings the code column back, overlaid on the top-left of the
// right pane. Nothing is rendered while the column is already showing (its own
// header holds the button that hides it).
fn view_reveal_code(model: Model) -> Element(Msg) {
  case model.code_open {
    True -> element.none()
    False ->
      html.button(
        [
          attr.class("icon-btn reveal-code"),
          attr.attribute("title", "Show code"),
          event.on_click(ToggleCode),
        ],
        [html.text("⟩")],
      )
  }
}

// ── Main ───────────────────────────────────────────────────────────────────────

pub fn main() -> Nil {
  let app = lustre.application(init, update, view)
  let assert Ok(_) = lustre.start(app, "#app", Nil)
  Nil
}
