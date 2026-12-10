#include "Core.h"
#include <Session.h>
#include <SamplerApp.h>
#include <SamplerUI.h>
#include <fstream>
#include <sstream>
#import <Foundation/Foundation.h>

Core::Core(const std::string& dataDir, const std::string& sampleDir) {
    dataDir_ = dataDir;
    session_ = std::make_unique<Session>(44100);   // the FM-1 runs its USB audio at 44.1 kHz, so the whole engine does too (AudioIO converts if the route differs)
    session_->setDataDir(dataDir); session_->setSampleDir(sampleDir);   // before the app: it reads the library and loads the first samples
    app_ = std::make_unique<SamplerApp>(*session_, [this](const uint8_t* m, size_t n) { out_.insert(out_.end(), m, m + n); });
    ui_ = std::make_unique<SamplerUI>(*app_);
    SamplerApp::MidiMappings mappings;
    NSString* saved = [[NSUserDefaults standardUserDefaults] stringForKey:@"FM1MidiMappings"];
    if (saved) {
        NSArray<NSString*>* lines = [saved componentsSeparatedByString:@"\n"];
        for (NSString* line in lines) {
            NSArray<NSString*>* v = [line componentsSeparatedByString:@" "];
            if (v.count == 7) {
                mappings[[v[0] intValue]] = SamplerApp::MidiMapping{[v[1] intValue], [v[2] intValue], [v[3] intValue], [v[4] intValue], [v[5] floatValue], [v[6] floatValue]};
            } else if (v.count == 4) {
                mappings[[v[0] intValue]] = SamplerApp::MidiMapping{0, [v[1] intValue], [v[2] intValue], [v[3] intValue], 0, 0};
            }
        }
    }
    if (!saved) {
        std::ifstream f(dataDir_ + "/midi-mappings.txt");
        int key, kind, track, page, knob;
        float x, y;
        while (f >> key >> kind >> track >> page >> knob >> x >> y)
            mappings[key] = SamplerApp::MidiMapping{kind, track, page, knob, x, y};
        f.clear();
        f.seekg(0);
        int cc, oldTrack, oldPage, oldKnob;
        while (f >> cc >> oldTrack >> oldPage >> oldKnob)
            if (mappings.find(cc) == mappings.end())
                mappings[cc] = SamplerApp::MidiMapping{0, oldTrack, oldPage, oldKnob, 0, 0};
    }
    app_->setMidiMappings(mappings);
}
Core::~Core() = default;

void Core::midiIn(const uint8_t* d, size_t n) {
    std::lock_guard<std::mutex> l(mtx_);
    for (size_t i = 0; i < n; i++) {
        const uint8_t s = d[i];
        if (s >= 0xf8) continue;                        // real time (clock, active sensing): may come anywhere, even inside a SysEx
        if (inSx_) {                                    // SysEx from the FM-1 (scale state, redraw request), may span calls
            if (s >= 0x80 && s != 0xf7) { inSx_ = false; i--; continue; }   // anything else that starts a message ends a broken SysEx
            if (sx_.size() < 256) sx_.push_back(s);
            if (s == 0xf7) { inSx_ = false; app_->onSysex(sx_.data(), sx_.size()); }
            continue;
        }

        if (s == 0xf0) { inSx_ = true; sx_.assign(1, s); msgLen_ = 0; continue; }
        if (s >= 0xf0) { msgLen_ = 0; continue; }
        if (s >= 0x80) { msg_[0] = s; msgLen_ = 1; msgNeed_ = ((s & 0xf0) == 0xc0 || (s & 0xf0) == 0xd0) ? 2 : 3; continue; }
        if (msgLen_ == 0) continue;                     // a data byte without a status
        msg_[msgLen_++] = s;
        if (msgLen_ == msgNeed_) { if (msgNeed_ == 3) app_->onMidi(msg_, 3); msgLen_ = 1; }   // running status: the status stays
    }
}

void Core::midiExternalIn(const uint8_t* d, size_t n) {
    std::lock_guard<std::mutex> l(mtx_);
    uint8_t msg[3] = {0, 0, 0};
    int len = 0, need = 3;
    for (size_t i = 0; i < n; i++) {
        const uint8_t s = d[i];
        if (s >= 0xf8) continue;
        if (s >= 0x80) {
            msg[0] = s;
            len = 1;
            need = ((s & 0xf0) == 0xc0 || (s & 0xf0) == 0xd0) ? 2 : 3;
        } else if (len) {
            msg[len++] = s;
            if (len == need) {
                const int type = msg[0] & 0xf0;
                if (type == 0x90 && msg[2] > 0) {
                    app_->midiNote(msg[1], true);
                    SamplerApp::MidiMapping m = app_->midiMapping(-(msg[1] + 1));
                    if (m.kind == 1) { ui_->touch(0, m.x, m.y, 0); ui_->touch(2, m.x, m.y, 0); }
                    NSMutableString* saved = [NSMutableString string];
                    for (const auto& mapping : app_->midiMappings())
                        [saved appendFormat:@"%d %d %d %d %d %.3f %.3f\n", mapping.first, mapping.second.kind, mapping.second.track, mapping.second.page, mapping.second.knob, mapping.second.x, mapping.second.y];
                    [[NSUserDefaults standardUserDefaults] setObject:saved forKey:@"FM1MidiMappings"];
                    [[NSUserDefaults standardUserDefaults] synchronize];
                    std::ofstream f(dataDir_ + "/midi-mappings.txt", std::ios::trunc);
                    f << saved.UTF8String;
                } else if (type == 0x80 || (type == 0x90 && msg[2] == 0)) {
                    app_->midiNote(msg[1], false);
                }
                else if (type == 0xb0) {
                    app_->midiCc(msg[1], msg[2]);
                    SamplerApp::MidiMapping m = app_->midiMapping(msg[1]);
                    if (m.kind == 1) { ui_->touch(0, m.x, m.y, 0); ui_->touch(2, m.x, m.y, 0); }
                    NSMutableString* saved = [NSMutableString string];
                    for (const auto& m : app_->midiMappings())
                        [saved appendFormat:@"%d %d %d %d %d %.3f %.3f\n", m.first, m.second.kind, m.second.track, m.second.page, m.second.knob, m.second.x, m.second.y];
                    [[NSUserDefaults standardUserDefaults] setObject:saved forKey:@"FM1MidiMappings"];
                    [[NSUserDefaults standardUserDefaults] synchronize];
                    std::ofstream f(dataDir_ + "/midi-mappings.txt", std::ios::trunc);
                    f << saved.UTF8String;
                }
                len = 1;
            }
        }
    }
}

void Core::setMidiLearn(bool on) { std::lock_guard<std::mutex> l(mtx_); app_->setMidiLearn(on); }
bool Core::midiLearn() const { std::lock_guard<std::mutex> l(mtx_); return app_->midiLearn(); }

std::vector<uint8_t> Core::tick(uint32_t nowMs) {
    std::lock_guard<std::mutex> l(mtx_);
    app_->tick(nowMs);
    std::vector<uint8_t> r; r.swap(out_);
    return r;
}
bool Core::wantFile() { std::lock_guard<std::mutex> l(mtx_); return app_->wantFile(); }
void Core::importFile(const std::string& p) { std::lock_guard<std::mutex> l(mtx_); app_->importFile(p); }
void Core::say(const std::string& m) { std::lock_guard<std::mutex> l(mtx_); app_->say(m); }
void Core::uiLink(bool midi, bool usb) { std::lock_guard<std::mutex> l(mtx_); ui_->setLink(midi, usb); }
void Core::uiFrame(float w, float h, uint32_t now, std::vector<UiOp>& out) {
    std::lock_guard<std::mutex> l(mtx_);
    ui_->setSize(w, h, 0, 0);
    ui_->frame(now);
    out = ui_->ops();
}
void Core::uiTouch(int action, float x, float y, uint32_t now) { std::lock_guard<std::mutex> l(mtx_); ui_->touch(action, x, y, now); }
void Core::setExtraRows(std::function<std::vector<SamplerUIExtraRow>()> rows) { std::lock_guard<std::mutex> l(mtx_); ui_->setExtraRows(std::move(rows)); }
void Core::playNote(int note, bool down) { std::lock_guard<std::mutex> l(mtx_); app_->playNote(note, down); }
bool Core::micTakeWaiting() {
    std::lock_guard<std::mutex> l(mtx_);
    // the loop's source is private to the engine; its own status line says when the armed take waits for the microphone
    return app_->micState() != 0 || (session_->status().freeArmed && app_->loopText() == "WAITING FOR SOUND");
}
void Core::cancelMicTake() { std::lock_guard<std::mutex> l(mtx_); if (app_->micState() == 1) app_->micSample(); }
std::string Core::diagLine() {
    std::lock_guard<std::mutex> l(mtx_);
    const Session::Status st = session_->status();
    int voices = 0; for (int t = 0; t < Session::kTracks; t++) voices += st.voiceN[t];
    char b[256];
    snprintf(b, sizeof b, "cpu %.1f%% peak %.3f voices %d playing %d loop %.2fs bars %d bpm %.1f track %d page %s mic %d sample '%s'",
             st.cpu_permille / 10.0, st.master_peak, voices, st.playing, st.loopSamples / 44100.0, st.loopBars, st.bpm, app_->track() + 1,
             SamplerApp::pageName(app_->page()), app_->micState(), app_->sampleLabel(app_->track()).c_str());
    return b;
}
