import 'dart:js_interop';

@JS('window.epClaimSplash')
external JSFunction? get _claimSplash;

bool get hasSplash => _claimSplash != null;

bool claimSplash(bool dark) {
  final claim = _claimSplash;
  if (claim == null) return false;
  return claim.callAsFunction(null, dark.toJS) == true.toJS;
}
