# Accessibility statement

EdKest Narrator is committed to making its apps usable for as many people as possible.

## Our approach

We design and test EdKest Narrator and EdKest Studio for keyboard use and macOS accessibility technologies, including VoiceOver. We aim to provide meaningful names and labels for controls, preserve keyboard focus during updates, and expose equivalent text and controls for audio features where practical.

The primary Narrator app is built with SwiftUI. The Studio alternative is built with Electron. Both provide English and Russian text in the narration interface; Narrator also supports German, French, Spanish, Italian and Portuguese script languages.

## Compatibility

The apps run on Apple silicon Macs and require macOS 14 or newer. Accessibility depends on the features supplied by macOS, the app framework and assistive hardware or software.

We use the macOS settings for text size, contrast and reduced motion where the underlying framework provides them. Not every part of the audio editing workspace has been tested with every size or contrast setting.

## Known limitations

The project is in source alpha. Real-device and assistive-technology checks are still in progress. Known areas that need more hands-on testing include:

- VoiceOver navigation and focus in narration and singing editors
- Keyboard navigation and focus recovery after dialogs, cancellation and retakes
- Microphone permission, denial and recovery
- Audio previews and visual representations of pitch, timing and lyrics
- High text size, contrast and zoom combinations
- Complex mouse, trackpad and touch alternatives for clip editing

The portable code checks cover some keyboard and selection behavior, but they do not replace real listening or assistive-technology testing. Audio quality can vary, and the software cannot guarantee a particular emotional delivery.

## Ongoing work

We maintain a release checklist for native VoiceOver, keyboard, microphone and hardware checks. Report a problem by [opening an issue](https://github.com/ed-ke-st/edkest-narrator/issues/new?template=bug_report.yml). Please include:

- The app and version
- macOS and hardware versions
- The assistive technology or keyboard being used
- The steps needed to reproduce the problem
- The result you expected and the result you received

Please do not include recordings, private scripts, credentials or personal project files in an issue.

## Feedback

Accessibility feedback is welcome and should be actionable. We use reports to improve labels, focus behavior, keyboard alternatives and audio controls.

This statement was last reviewed on 1 January 2027.
