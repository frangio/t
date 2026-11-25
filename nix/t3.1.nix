# The T 3.1 distribution from MIT's archive of the Yale T project, one
# fixed-output download per file.
#
#   files.<name>  one file of the distribution
#   dist          all of them in one directory
{ fetchurl, linkFarm }:
let
  url = "https://groups.csail.mit.edu/mac/ftpdir/t3.1";

  sha256 = {
    "README" = "6c59a6d6178d79eaeba8acc1a293a10087f63d118e32adff054cbd5446b0fc9f";
    "apollo_sr10_bl" = "eb2f26f4990715bc687fc01c524a6ad93a911053eb0962fbb830d46c6555c119";
    "apollot.tar.Z" = "a88b6b259631b16c3329cc828395911f4f95da1eabba9f7ab04a7e1b5648e86f";
    "apollot_sr10.tar.Z" = "67ab0c4caae322bb2ebae833ffda124328e3f688fe1d460ce0e1fae9b9a6b144";
    "doc.tar.Z" = "b1ceb738615ff106f2052823c5e57017496de51f368305c24bba664d51b54c52";
    "encore.tar.Z" = "e8b2c769048be6b5e7f105f0c79da5751dc1b444c8938425cf2bb79ef6c62224";
    "encore_sources.tar.Z" = "2b5d74f22fe13c5f3fac38e9529686e89124d7b2093d6cd913342ac87d72d615";
    "foreign.tex" = "a54ef3ea422e6f29169f066aa1ba332a8e54b27351ce56731952968a0450dd05";
    "hpt.tar.Z" = "1c389ee0689e9dd0cb5394f97dc73b50d63b78aa6e1dc341a3b8ce6a558cedcd";
    "m68fix.t" = "7baf6f9a2ddb12a249544485eff14e95b91779a00c0fbfbdddfeeaec35ed894b";
    "mac.tar.Z" = "3f6470ece6f63eb211cfc305b165f321033ca3db99ece823896f68c8504f80d1";
    "manual.Z" = "3338593c33b411866a87df479593bfee961d8677b4cff85d5e264890d177f1e4";
    "ofix5.t" = "3daeb079e13ad2f78a5c8c7eee4b230143bc1cf643076f474795dcd9c333a3c6";
    "pmax.tar.Z" = "c5be087044e191c1281f24f891c936c481a7619d06eb36be6815ae0fa045a120";
    "release_notes_3.0.tex" = "74465ec5e5e1842dc1ead61f32496e9f8f26d867b8306540f2dd3365125920e3";
    "release_notes_3.1" = "1e77513abbd8b1a8edf0e924707269fddcde14214b27ec7203581ca2567e142c";
    "risc_sources.tar.Z" = "1766834694ca62f78d1ff2dfc6ca3fdad1faabd226734649e0ef8395bb2dc264";
    "sources.tar.Z" = "76221247c0f5e718a9194197e1cc20e0e12d863c7c24200be528e332c524ac57";
    "sparc.Z" = "aab06ac241073665b2bc46b0ea88a4809c9350de15195e446bb9cc3261c6e00d";
    "sparc.tar.Z" = "beefd3f71a61593bf513939fe30ffb045e778120fde558be7ef3dd9f7b156dba";
    "sunt.tar.Z" = "9b5ce34ef0ddae876817d1389b9dc20cf6e23e7d5b3d4ab51b3f156eb4acbd57";
    "tfix5.t" = "ce519bc56b09063169454aae8e902781ba255ac26e40a03969f41e01f303a2c2";
    "vaxt.tar.Z" = "7bc2bc50fd06d67038dfc4ed927b4e29d98962bcf6a4eb8aefaeaa9998d5afd8";
  };

  files = builtins.mapAttrs (
    name: hash:
    fetchurl {
      url = "${url}/${name}";
      name = "t3.1-${name}";
      sha256 = hash;
    }
  ) sha256;
in
{
  inherit files;
  dist = linkFarm "t3.1-dist" files;
}
