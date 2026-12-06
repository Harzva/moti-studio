from __future__ import annotations

import plistlib
from pathlib import Path


MICROPHONE_USAGE = (
    'Moti uses the microphone for optional voice-driven coding prompts.'
)
SPEECH_RECOGNITION_USAGE = (
    'Moti uses speech recognition for optional voice-driven coding prompts.'
)
LOCAL_NETWORK_USAGE = (
    'Moti connects to your local Mac render worker to render and verify HTML motion videos.'
)
BACKGROUND_TASK_IDENTIFIERS = (
    'com.pravera.flutter_foreground_task.refresh',
)


def prepare(plist: Path) -> None:
    """Write privacy usage descriptions and background task identifiers into Info.plist."""
    document = plistlib.loads(plist.read_bytes())
    if not isinstance(document, dict):
        raise ValueError(f'Expected a dictionary at the root of {plist}.')

    document['NSMicrophoneUsageDescription'] = MICROPHONE_USAGE
    document['NSSpeechRecognitionUsageDescription'] = SPEECH_RECOGNITION_USAGE
    document['NSLocalNetworkUsageDescription'] = LOCAL_NETWORK_USAGE
    existing_bg_tasks = document.get('BGTaskSchedulerPermittedIdentifiers')
    bg_tasks = (
        [item for item in existing_bg_tasks if isinstance(item, str)]
        if isinstance(existing_bg_tasks, list)
        else []
    )
    for identifier in BACKGROUND_TASK_IDENTIFIERS:
        if identifier not in bg_tasks:
            bg_tasks.append(identifier)
    document['BGTaskSchedulerPermittedIdentifiers'] = bg_tasks
    plist.write_bytes(
        plistlib.dumps(
            document,
            fmt=plistlib.FMT_XML,
            sort_keys=False,
        )
    )


def main() -> None:
    prepare(Path('ios/Runner/Info.plist'))


if __name__ == '__main__':
    main()
