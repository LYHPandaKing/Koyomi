# Third-party notices

## KSPlayer

Koyomi test builds use KSPlayer 2.3.4 from https://github.com/kingslay/KSPlayer.

KSPlayer 2.3.4 is distributed under the GNU General Public License version 3.0. Its source code and licence text are available from the upstream repository and from the Swift Package Manager checkout used during the build.

## FFmpegKit and DisplayCriteria

KSPlayer 2.3.4 depends on FFmpegKit and DisplayCriteria. FFmpegKit is pinned to 6.1.3 in `project.yml`. Their respective upstream licences apply.

## Test media

The test app streams public Internet Archive items; no test media is bundled in the IPA.

- Tears of Steel: https://archive.org/details/Tears-of-Steel
- Elephants Dream: https://archive.org/details/ElephantsDream

The bundled `KoyomiTest.srt` is a synthetic test subtitle created for this project. It is not a transcription of either film.
