//// Sinal's OTP application callback. The application supervises the holder
//// of the subscriber table and the janitor that removes the subscriptions
//// of owners that exit, so every subscription has both without the caller
//// starting them.

import gleam/dynamic.{type Dynamic}
import gleam/erlang/process.{type Pid}
import gleam/otp/actor
import gleam/otp/static_supervisor as supervisor
import sinal/internal/holder
import sinal/internal/janitor

pub fn start(
  _type: Dynamic,
  _arguments: Dynamic,
) -> Result(Pid, actor.StartError) {
  case
    supervisor.new(supervisor.OneForOne)
    |> supervisor.add(holder.supervised())
    |> supervisor.add(janitor.supervised())
    |> supervisor.start
  {
    Ok(started) -> Ok(started.pid)
    Error(error) -> Error(error)
  }
}

pub fn stop(_state: Dynamic) -> Nil {
  Nil
}
