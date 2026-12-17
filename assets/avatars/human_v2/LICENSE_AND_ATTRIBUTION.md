# `human_v2` Avatar — License & Attribution

- **Source Model**: `mpfb.glb` from [met4citizen/TalkingHead](https://github.com/met4citizen/TalkingHead) (MIT License), authored with [MPFB2 / MakeHuman Community](https://static.makehumancommunity.org/mpfb.html) system & community assets (CC0 1.0 Universal / Public Domain).
- **Components Included**:
  - Realistic full-body human base mesh (`Human` / `young_lightskinned_female_diffuse2`) — MakeHuman CC0
  - Casual outfit (`female_casualsuit01` diffuse + normal maps) — MakeHuman CC0
  - Ponytail hair (`ponytail01` with `PonytailRoot/1/2/3` bones) — MakeHuman CC0
  - High-poly realistic eyes (`high-poly` / `brown_eye`) — MakeHuman CC0
  - 3D eyebrows & eyelashes (`mindfront_eyebrows_02`, `mindfront_eyelashes_02`) — MakeHuman Community CC0
  - 3D teeth & tongue (`teeth_base`, `tongue01`) — MakeHuman CC0
  - ARKit + Oculus facial blendshapes & Mixamo-compatible humanoid rig — TalkingHead / MPFB (CC0 / MIT)
- **SceneKit Conversion & Calibration**:
  - Converted and SMPL-22 calibrated into native SceneKit `character.scn` + `skeleton_contract.json` by `training/assets/prepare_avatar.py`.
  - Preserves full `SCNSkinner` skinning, native additive `SCNMorpher` ARKit + Oculus blendshapes (with vertex + normal deltas), PBR materials, and canonicalized Mixamo-standard finger curl/splay axes across all 30 finger bones.
