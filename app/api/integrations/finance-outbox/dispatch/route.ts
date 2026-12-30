import {createHmac,timingSafeEqual} from "crypto";
import {NextRequest,NextResponse} from "next/server";
import {supabaseServer} from "@/lib/supabaseServer";

export const runtime="nodejs";
export const dynamic="force-dynamic";

function safeEqual(a:string,b:string){
 const left=Buffer.from(a);const right=Buffer.from(b);
 return left.length===right.length&&timingSafeEqual(left,right);
}

export async function POST(request:NextRequest){
 const cronSecret=process.env.CRON_SECRET;
 const financeUrl=process.env.FINANCE_OFFICE_WEBHOOK_URL;
 const hmacSecret=process.env.TPSK_FINANCE_HMAC_SECRET;
 if(!cronSecret||!financeUrl||!hmacSecret){
  return NextResponse.json({error:"Finance outbox dispatcher is not configured"},{status:503});
 }
 const authorization=request.headers.get("authorization")??"";
 if(!safeEqual(authorization,`Bearer ${cronSecret}`)){
  return NextResponse.json({error:"Unauthorized"},{status:401});
 }

 const {data:events,error}=await supabaseServer.from("finance_outbox")
  .select("event_id,event_type,payload,payload_hash,attempts,next_attempt_at")
  .eq("status","pending").lte("next_attempt_at",new Date().toISOString()).order("created_at",{ascending:true}).limit(50);
 if(error)return NextResponse.json({error:"Unable to read Finance outbox"},{status:500});
 if(!events?.length)return NextResponse.json({delivered:0,failed:0,remaining:0});

 let delivered=0;let failed=0;
 for(const event of events){
  const body=JSON.stringify({
   event_id:event.event_id,
   event_type:event.event_type,
   payload_hash:event.payload_hash,
   ...event.payload
  });
  const timestamp=Math.floor(Date.now()/1000).toString();
  const signature=createHmac("sha256",hmacSecret).update(`${timestamp}.${event.event_id}.${body}`).digest("hex");
  try{
   const response=await fetch(financeUrl,{
    method:"POST",
    headers:{
     "content-type":"application/json",
     "x-tpsk-timestamp":timestamp,
     "x-tpsk-signature":signature,
     "x-tpsk-event-id":event.event_id
    },
    body,
    cache:"no-store"
   });
   if(!response.ok){
    const detail=(await response.text()).slice(0,500);
    const attempts=event.attempts+1;
    const delayMs=Math.min(60*60*1000,1000*2**Math.min(attempts,12));
    await supabaseServer.from("finance_outbox").update({
     attempts,next_attempt_at:new Date(Date.now()+delayMs).toISOString(),
     status:attempts>=10?"dead_letter":"pending",
     last_error:`HTTP ${response.status}: ${detail}`
    }).eq("event_id",event.event_id).eq("status","pending");
    failed++;continue;
   }
   const {data:marked,error:markError}=await supabaseServer.from("finance_outbox").update({
    status:"delivered",delivered_at:new Date().toISOString(),attempts:event.attempts+1,last_error:null
   }).eq("event_id",event.event_id).eq("status","pending").select("event_id").maybeSingle();
   if(markError||!marked){failed++;continue;}
   delivered++;
  }catch(error){
   const attempts=event.attempts+1;
   const delayMs=Math.min(60*60*1000,1000*2**Math.min(attempts,12));
   await supabaseServer.from("finance_outbox").update({
    attempts,next_attempt_at:new Date(Date.now()+delayMs).toISOString(),
    status:attempts>=10?"dead_letter":"pending",
    last_error:String(error).slice(0,500)
   }).eq("event_id",event.event_id).eq("status","pending");
   failed++;
  }
 }
 const {count}=await supabaseServer.from("finance_outbox").select("event_id",{count:"exact",head:true}).eq("status","pending");
 return NextResponse.json({delivered,failed,remaining:count??null});
}
