/// Where the app looks for new versions.
///
/// Set this to your public GitHub repository as 'owner/repo', for example
/// 'riya/backbench'. Each GitHub release of that repo must contain a
/// `version.json` made by `tool/make_release.py`, plus the APKs it lists.
///
/// Leave it empty to turn update checks off.
const updateRepo = 'itsdannydev/backbench';

/// The newest release's manifest. GitHub redirects `latest/download` to the
/// newest published (non-draft, non-pre-release) release.
String get updateManifestUrl => updateRepo.isEmpty
    ? ''
    : 'https://github.com/$updateRepo/releases/latest/download/version.json';
