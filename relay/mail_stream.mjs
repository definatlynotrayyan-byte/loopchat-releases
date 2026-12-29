// Foreground-only opt-in delivery of an already durable encrypted envelope.
// Alert/FCM credentials keep their existing content-free notification scope.
export function foregroundMail(directory,account,row){
  for(const socket of directory.ctx.getWebSockets?.(`event:${account}`)??[]){
    try{
      const scope=socket.deserializeAttachment?.();
      const packet=scope?.account===account&&scope?.delivery==='sealed-v1'
        ?{account,kind:'mail',mail:row}:{account};
      socket.send(JSON.stringify(packet));
    }catch{try{socket.close();}catch{}}
  }
}
