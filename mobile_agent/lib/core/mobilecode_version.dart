class MobileCodeVersion {
  const MobileCodeVersion._();

  static const String semantic = '0.2.0';
  static const int buildNumber = 69;
  static const String tag = 'v$semantic';
  static const String display = tag;
  static const String githubRepoUrl = 'https://github.com/Harzva/moti-studio';
  static const String releaseUrl = '$githubRepoUrl/releases/tag/$tag';
  static const String androidDownloadUrl =
      '$githubRepoUrl/releases/download/$tag/moti-studio-$tag.apk';
}
