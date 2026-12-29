// Apple alerts are displayed by the OS when Dart is suspended. Apply signed
// account preferences before handing a generic hint to APNs; Android retains
// its existing native preference checks and data-only messages.
export function applePushPreferences(value) {
  if (!value || typeof value !== 'object' || Array.isArray(value) ||
      ['enabled','doNotDisturb','sound','incomingCalls'].some(k=>typeof value[k]!=='boolean') ||
      !Array.isArray(value.muted) || value.muted.length>500 ||
      value.muted.some(id=>typeof id!=='string'||!/^[A-Za-z0-9:_-]{1,128}$/.test(id))) {
    const error=Error('Invalid notification preferences');error.status=400;throw error;
  }
  return Object.fromEntries(['enabled','doNotDisturb','sound','incomingCalls','muted'].map(k=>[k,k==='muted'?[...new Set(value.muted)]:value[k]]));
}

export function pushOptions(registration, extra={}) {
  return {...extra,...(registration.platform==='apple'?{
    platform:'apple',preferences:registration.preferences,
  }:{})};
}
