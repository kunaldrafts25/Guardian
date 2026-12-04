r"""Check synthetic voice prompts and Android system sounds using local LiteRT.

Use a Python environment with mediapipe==0.10.32 and numpy. Supply the official
YAMNet model from https://storage.googleapis.com/mediapipe-models/audio_classifier/yamnet/float32/1/yamnet.tflite
and mono 16-bit PCM WAV fixtures at 16 kHz, between two and thirty seconds.

    python scripts/litert_audio_qa.py --model yamnet.tflite \
        --speech synthetic-practice.wav --sound system-ringtone.wav

The tool reads local fixtures and prints anonymous pass counts. The sound check
requires non-silent audio (RMS above -60 dBFS) without detected speech. It classifies
audio content only. A positive result cannot establish intelligibility, a
working microphone, carrier audio, a person's identity or distress. Use
synthetic voices and platform sounds. In the initial desktop trial it detected
12/12 clean or low-volume synthetic clips and only 3/6 noisy speech clips.
"""

import argparse
import hashlib
import sys
import wave
from pathlib import Path


MODEL_SHA256 = "4d8b4a53282dc83ef04e3e7dbc4fbc98082e34e44ed798e16c3a0cdd4c584faf"
SAMPLE_RATE = 16_000


def read_pcm(path):
    with wave.open(str(path), "rb") as clip:
        frames = clip.getnframes()
        if (clip.getframerate(), clip.getnchannels(), clip.getsampwidth()) != (SAMPLE_RATE, 1, 2):
            raise ValueError("fixtures must be 16 kHz mono 16-bit PCM WAV")
        if not 2 * SAMPLE_RATE <= frames <= 30 * SAMPLE_RATE:
            raise ValueError("fixture duration must be between two and thirty seconds")
        data = clip.readframes(frames)
        if len(data) != frames * 2:
            raise ValueError("fixture PCM data is truncated")
        return data


def detect_speech(classifier, audio_data, samples):
    clip = audio_data.create_from_array(samples, sample_rate=SAMPLE_RATE)
    windows = classifier.classify(clip)
    speech_windows = sum(
        any(label.category_name == "Speech" and label.score >= 0.50
            for label in window.classifications[0].categories)
        for window in windows
    )
    return speech_windows >= 2


def main():
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--model", type=Path, required=True)
    parser.add_argument("--speech", type=Path, action="append", default=[])
    parser.add_argument("--sound", type=Path, action="append", default=[],
                        help="non-silent, non-speech fixture such as an Android ringtone")
    args = parser.parse_args()
    if not (args.speech or args.sound):
        parser.error("supply at least one --speech or --sound fixture")
    try:
        model = args.model.read_bytes()
    except OSError:
        parser.error("unable to read the local model")
    if hashlib.sha256(model).hexdigest() != MODEL_SHA256:
        parser.error("local model has the wrong SHA-256")

    try:
        import numpy as np
        from mediapipe import tasks
    except ImportError:
        parser.error("install mediapipe==0.10.32 and numpy in the QA environment")

    options = tasks.audio.AudioClassifierOptions(
        base_options=tasks.BaseOptions(model_asset_buffer=model),
        category_allowlist=["Speech"],
    )
    failures = 0
    with tasks.audio.AudioClassifier.create_from_options(options) as classifier:
        for expected, fixtures in ((True, args.speech), (False, args.sound)):
            if not fixtures:
                continue
            group = "speech" if expected else "sound"
            passed = 0
            for index, path in enumerate(fixtures, start=1):
                try:
                    pcm = read_pcm(path)
                except (OSError, EOFError, wave.Error, ValueError) as error:
                    detail = str(error) if isinstance(error, ValueError) else "unreadable WAV"
                    parser.error(f"{group} fixture {index}: {detail}")
                samples = np.frombuffer(pcm, dtype="<i2").astype(np.float32) / 32768
                has_signal = np.mean(samples ** 2) > 1e-6
                matched = has_signal and (
                    detect_speech(classifier, tasks.components.containers.AudioData, samples) == expected
                )
                if matched:
                    passed += 1
                else:
                    print(f"{group} fixture {index} did not match", file=sys.stderr)
            failures += len(fixtures) - passed
            print(f"{group}: {passed}/{len(fixtures)} matched")
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
